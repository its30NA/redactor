//! The Tauri app: window, plugins, hotkey, idle timer, lock watcher and settings changes.

use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;

use tauri::webview::NewWindowResponse;
use tauri::{
    AppHandle, Emitter, Manager, RunEvent, WebviewUrl, WebviewWindow, WebviewWindowBuilder,
    WindowEvent,
};
use tauri_plugin_global_shortcut::ShortcutState;
use tauri_plugin_notification::NotificationExt;

use crate::cli;
use crate::clipscrub::{self, ClipStatus, ClipboardScrub};
use crate::commands::{self, Notice};
use crate::engines::Profile;
use crate::hotkey::{self, Hotkey};
use crate::os::Os;
use crate::pending::{Take, Timer, When};
use crate::platform::{self, HotkeyMode};
use crate::settings::{Loaded, Settings, SettingsFile};
use crate::state::{self, AppState, Shared, Start};
use crate::tray;
use crate::wipe::WipeReason;

pub const MAIN: &str = "main";

/// Starts the app. Returns only when this desktop is not supported, before any window or
/// Tauri call; otherwise the process ends inside the event loop.
pub fn run() -> Result<(), platform::Unavailable> {
    let platform = platform::native()?;
    let settings_file = SettingsFile::for_os(platform.os);
    let (settings, loaded) = settings_file
        .as_ref()
        .map(SettingsFile::load_noting)
        .unwrap_or_default();
    let settings = settings.without_unsupported(platform.shield);
    let shared: Shared = Arc::new(AppState::new(settings, settings_file, platform));
    let reopen = shared.platform.reopen;

    let mut builder = tauri::Builder::default();
    if platform::single_instance_usable(platform::IDENTIFIER) {
        // Must come first: a second launch focuses this window, or cleans the clipboard when
        // it carries `--scrub-clipboard`, and exits.
        builder = builder.plugin(tauri_plugin_single_instance::init(|app, args, _cwd| {
            if cli::scrub_requested(&args) {
                hotkey_pressed(app);
            } else {
                show_main(app);
            }
        }));
    } else {
        eprintln!("{SINGLE_INSTANCE_OFF}");
    }
    let app = builder
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, _shortcut, event| {
                    if event.state == ShortcutState::Pressed {
                        hotkey_pressed(app);
                    }
                })
                .build(),
        )
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_dialog::init())
        .manage(shared.clone())
        .invoke_handler(tauri::generate_handler![
            commands::scan,
            commands::read_clipboard,
            commands::copy_text,
            commands::open_text_file,
            commands::save_text_file,
            commands::session_list,
            commands::session_remember,
            commands::session_add,
            commands::session_forget,
            commands::session_clear,
            commands::get_settings,
            commands::set_settings,
            commands::app_info,
            commands::scrub_clipboard,
        ])
        .setup(move |app| {
            let handle = app.handle().clone();
            let st = state::state(&handle);
            if loaded == Loaded::KeptAsBad {
                commands::post_status(&handle, Some(Notice::SettingsUnreadable));
            }
            let settings = st.settings();
            create_main_window(&handle, &settings)?;
            if st.platform.tray {
                let shield = st.platform.shield.then_some(settings.content_protection);
                tray::build(&handle, shield, st.platform.tray_click_opens_menu)?;
            }
            if st.platform.hotkey.mode() == HotkeyMode::Portal {
                start_hotkey_in_background(&handle);
            } else {
                st.platform
                    .hotkey
                    .listen(&handle, Arc::new(hotkey_pressed), Arc::new(hotkey_lost));
                // Another app may hold the key; the app still runs, and Settings can pick
                // another one.
                register_at_start(&handle, &settings.hotkey);
            }
            start_idle_timer(handle.clone());
            let lock_handle = handle.clone();
            st.platform.lock.spawn(Box::new(move |reason| {
                let st = state::state(&lock_handle);
                if st.settings().wipe_on_lock && st.wiper.has_content() {
                    state::wipe(&lock_handle, reason);
                }
            }));
            // Build the engine now, off the UI thread, so the first scan is fast.
            let warm = state::state(&handle);
            std::thread::spawn(move || {
                warm.engines.get(true);
            });
            if cli::scrub_requested(&cli::args()) {
                if st.platform.clipboard.needs_focus() {
                    hold_start_scrub(&handle);
                } else {
                    // At once: the raw clipboard must not stay pasteable while the page loads.
                    // Its result waits for the page (`AppState::scrub_results`).
                    hotkey_pressed(&handle);
                }
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            if window.label() != MAIN {
                return;
            }
            if let WindowEvent::Focused(true) = event {
                scrub_if_pending(window.app_handle());
            }
            if let WindowEvent::CloseRequested { api, .. } = event {
                let app = window.app_handle();
                let st = state::state(app);
                if st.settings().tray_mode && st.platform.tray {
                    api.prevent_close();
                    let _ = window.hide();
                    if !st.tray_notice_shown.swap(true, Ordering::SeqCst) {
                        notify(app, st.platform.tray_notice);
                    }
                } else {
                    quit(app);
                }
            }
        })
        .build(tauri::generate_context!())
        .unwrap_or_else(|_| std::process::abort());

    app.run(move |app, event| {
        if reopen(&event) {
            show_main(app);
        }
        if let RunEvent::Exit = event {
            let st = state::state(app);
            // Text the user copied from us stays pasteable after we are gone.
            st.platform.clipboard.keep_after_exit();
            // Zeroize the session secrets on the way out.
            st.wiper.wipe();
        }
    });
    Ok(())
}

/// Another user holds the single-instance socket: Redactor starts without it.
const SINGLE_INSTANCE_OFF: &str = "Redactor starts without its single-instance check: another user owns its socket in /tmp, so a second launch opens a second window.";

/// The hotkey's start where the desktop binds it: that can take long (a person may be reading
/// the desktop's dialog), so it runs on a thread of its own, never on the main thread. It holds
/// the settings lock throughout, taken before `setup` goes on, so a settings change waits for
/// it and the key it binds is the one the settings name.
fn start_hotkey_in_background(app: &AppHandle) {
    let app = app.clone();
    let (held, lock_taken) = std::sync::mpsc::channel::<()>();
    let started = std::thread::Builder::new()
        .name("hotkey-start".into())
        .spawn(move || {
            let st = state::state(&app);
            let _one_at_a_time = st.settings_change.lock().unwrap_or_else(|e| e.into_inner());
            let _ = held.send(());
            st.platform
                .hotkey
                .listen(&app, Arc::new(hotkey_pressed), Arc::new(hotkey_lost));
            // The desktop may refuse the key; the app still runs, and Settings can ask for
            // another one.
            register_at_start(&app, &st.settings().hotkey);
        });
    if started.is_ok() {
        // Nothing else holds the lock while `setup` runs: this waits only for the thread to start.
        let _ = lock_taken.recv();
    }
}

/// Registers the hotkey from Settings at start. When that fails (another app holds the key, the
/// desktop refused it), Settings shows it as not active and the window says so once.
fn register_at_start(app: &AppHandle, hotkey: &str) {
    let st = state::state(app);
    let registered = Hotkey::parse(hotkey, st.platform.os)
        .is_ok_and(|hk| st.platform.hotkey.register(app, &hk).is_ok());
    if !registered {
        set_hotkey_active(app, false, Some(Notice::HotkeyNotActive));
    }
}

/// The desktop dropped the hotkey it had bound: Settings shows it as not active and the window
/// says so (the desktop notification is the platform's). Handed to the platform in `listen`.
fn hotkey_lost(app: &AppHandle) {
    set_hotkey_active(app, false, Some(Notice::HotkeyLost));
}

/// Whether the hotkey works now. The window hears of a change, and of `notice` in any case.
fn set_hotkey_active(app: &AppHandle, active: bool, notice: Option<Notice>) {
    let was = state::state(app)
        .hotkey_active
        .swap(active, Ordering::SeqCst);
    if was != active || notice.is_some() {
        commands::post_status(app, notice);
    }
}

fn create_main_window(app: &AppHandle, settings: &Settings) -> tauri::Result<WebviewWindow> {
    let st = state::state(app);
    // Where the OS cannot hide the window, it is never marked as hidden.
    let protected = st.platform.shield && settings.content_protection;
    let os = st.platform.os;
    // The theme's background from the first frame on, instead of a white flash before the page
    // paints. The desktop's preference is known only once the window exists (below).
    let (r, g, b) = crate::first_frame::first_frame_rgb(settings.theme, None);
    let builder = WebviewWindowBuilder::new(app, MAIN, WebviewUrl::App("index.html".into()))
        .title("Redactor")
        .inner_size(1280.0, 800.0)
        .min_inner_size(960.0, 640.0)
        .center()
        .decorations(false)
        .background_color(tauri::window::Color(r, g, b, 255))
        .content_protected(protected)
        .incognito(true)
        .browser_extensions_enabled(false)
        .additional_browser_args(crate::browser_args::BROWSER_ARGS)
        .devtools(cfg!(debug_assertions))
        .on_navigation(move |url| allowed_origin(url, os))
        .on_new_window(|_url, _features| NewWindowResponse::Deny);
    // The page starts in the same theme as the window, not the OS's, until the UI loads settings.
    let builder = match crate::first_frame::page_theme_script(settings.theme) {
        Some(script) => builder.initialization_script(&script),
        None => builder,
    };
    // The page knows this OS from its first frame (its title bar and keys), not from app_info.
    let builder = match crate::first_frame::page_os_script(st.platform.name) {
        Some(script) => builder.initialization_script(&script),
        None => builder,
    };
    let window = st.platform.webview.prepare(builder).build()?;
    // `System`: the desktop's light or dark preference as the page sees it, read from the new
    // window before the event loop draws it, so a light desktop does not see a dark first frame.
    if settings.theme == crate::settings::Theme::System {
        let desktop = st.platform.webview.desktop_theme(&window);
        let rgb = crate::first_frame::first_frame_rgb(settings.theme, desktop);
        if rgb != (r, g, b) {
            let (r, g, b) = rgb;
            // Only the start colour: if it cannot be set, the page still paints its own.
            let _ = window.set_background_color(Some(tauri::window::Color(r, g, b, 255)));
        }
    }
    st.platform.webview.harden(&window);
    Ok(window)
}

/// Only the app's own origin (and the dev server in debug builds) may load in the window. Where
/// the OS serves the app over http (`Os::serves_app_over_http`) that is `http://tauri.localhost`
/// with no port; `useHttpsScheme` is off, so never https.
fn allowed_origin(url: &tauri::Url, os: Os) -> bool {
    match (url.scheme(), url.host_str()) {
        ("http", Some("tauri.localhost" | "isolation.localhost")) => {
            os.serves_app_over_http() && url.port().is_none()
        }
        ("tauri" | "isolation", _) => true,
        ("http", Some("localhost")) => cfg!(debug_assertions) && url.port() == Some(5173),
        _ => false,
    }
}

pub fn show_main(app: &AppHandle) {
    if let Some(w) = app.get_webview_window(MAIN) {
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
    }
}

pub fn quit(app: &AppHandle) {
    let st = state::state(app);
    st.platform.clipboard.keep_after_exit();
    st.wiper.wipe();
    app.exit(0);
}

pub fn notify(app: &AppHandle, body: &str) {
    let _ = app
        .notification()
        .builder()
        .title("Redactor")
        .body(body)
        .show();
}

/// A hotkey press, the tray's scrub item, `--scrub-clipboard` or the window's "Scrub now".
/// Where the clipboard needs the window in front and it is not, the window comes back and the
/// scrub waits for focus, up to [`crate::pending::PENDING_FOR`]. Otherwise the clipboard is
/// scrubbed now, off the calling thread.
pub fn hotkey_pressed(app: &AppHandle) {
    let st = state::state(app);
    // Numbered before any scrub can start for it, so the scrub that covers it reads this number.
    let press = st.presses.next();
    if st.platform.clipboard.needs_focus() && !main_is_focused(app) {
        // The waiting notice first: a fast focus can run the scrub as soon as it is armed, and
        // its result must not come before the notice it replaces.
        commands::emit_scrub_waiting(app, press);
        // Armed before the window is asked for, so the focus-in can never come first.
        if st.pending.arm(When::now(), press) && !spawn_expiry_timer(app) {
            // No timer: the press expired at once and the user was told; nothing waits.
            return;
        }
        // A focus-in between the check above and the arm found nothing to run: run it now.
        if main_is_focused(app) {
            scrub_if_pending(app);
            return;
        }
        show_main(app);
        notify(app, "Bring Redactor to the front to scrub the clipboard");
    } else {
        // A focus-in still queued from an earlier press must not scrub a second time: this
        // scrub covers that press too.
        st.pending.clear();
        st.presses.cover(press);
        scrub_and_notify(app);
    }
}

/// How long a `--scrub-clipboard` the app started with waits for the page at most.
const START_SCRUB_WAIT: Duration = Duration::from_secs(10);

/// `--scrub-clipboard` started the app where the clipboard works only while the window is in
/// front. That press shows the window and waits for focus, and the page cannot hear its
/// "waiting" notice before it listens, so the press waits for the page's first `app_info`
/// (asked for once it listens), or [`START_SCRUB_WAIT`] if the page never asks. Without a timer
/// thread it runs at once.
fn hold_start_scrub(app: &AppHandle) {
    state::state(app).start_scrub.hold();
    let handle = app.clone();
    let timer = std::thread::Builder::new()
        .name("start-scrub".into())
        .spawn(move || {
            std::thread::sleep(START_SCRUB_WAIT);
            run_start_scrub(&handle);
        });
    if timer.is_err() {
        run_start_scrub(app);
    }
}

/// Runs the held `--scrub-clipboard`, once: the page listens now, or it waited long enough.
pub fn run_start_scrub(app: &AppHandle) {
    if state::state(app).start_scrub.release() {
        hotkey_pressed(app);
    }
}

/// The one thread that tells the user a press waited for the window in vain. The window may
/// never come to the front, and a desktop may drop the notification, so it also tells the window
/// (it may be on screen, just not in front); the next focus does not notify a second time.
/// False: the thread could not start, so the press expired at once and the user was told.
fn spawn_expiry_timer(app: &AppHandle) -> bool {
    let handle = app.clone();
    let spawned = std::thread::Builder::new()
        .name("pending-expiry".into())
        .spawn(move || {
            let st = state::state(&handle);
            let mut timer = st.pending.timer();
            loop {
                match timer.step(When::now()) {
                    Timer::Sleep(left) => std::thread::sleep(left),
                    Timer::Expired(press) => {
                        notify(&handle, &clipscrub::expired().notice());
                        commands::emit_scrub_expired(&handle, press);
                        break;
                    }
                    Timer::Done => break,
                }
            }
        });
    if spawned.is_ok() {
        return true;
    }
    if let Some(press) = state::state(app).pending.timer_failed(When::now()) {
        notify(app, &clipscrub::expired().notice());
        commands::emit_scrub_expired(app, press);
    }
    false
}

/// The main window came to the front: runs the scrub a hotkey press left waiting, or says in
/// the window that it expired (the desktop may have dropped the notification).
fn scrub_if_pending(app: &AppHandle) {
    let st = state::state(app);
    match st.pending.take_on_focus(When::now()) {
        Take::Run(press) => {
            st.presses.cover(press);
            scrub_and_notify(app);
        }
        // The timer notified already; only the window still has to learn it.
        Take::Expired(press) => commands::emit_scrub_expired(app, press),
        // The timer has not spoken (it runs late): this is the only notice.
        Take::Lapsed(press) => {
            notify(app, &clipscrub::expired().notice());
            commands::emit_scrub_expired(app, press);
        }
        Take::Nothing => {}
    }
}

fn main_is_focused(app: &AppHandle) -> bool {
    app.get_webview_window(MAIN)
        .and_then(|w| w.is_focused().ok())
        .unwrap_or(false)
}

/// Scrubs the clipboard on a new thread and shows the result as a notification. While a scrub
/// waits to run already, it covers this call too: nothing more starts. If the thread cannot
/// start, the user and the window hear that the clipboard was not scrubbed.
fn scrub_and_notify(app: &AppHandle) {
    let st = state::state(app);
    let handle = app.clone();
    let start = st.scrubs.start(|| {
        std::thread::Builder::new()
            .name("clipboard-scrub".into())
            .spawn(move || {
                let r = state::state(&handle)
                    .scrubs
                    .run(|| scrub_clipboard_now(&handle));
                notify(&handle, &r.notice());
            })
            .is_ok()
    });
    if start == Start::Failed {
        let r = ClipboardScrub {
            status: ClipStatus::Error,
            removed: 0,
            by_label: Vec::new(),
            history_cleaned: false,
        };
        // Every press it was to cover counted on a scrub that never runs.
        commands::emit_scrub(app, &r, st.presses.covered());
        notify(app, &r.notice());
    }
}

/// Scrubs the clipboard with the current settings and tells the UI. Called one at a time.
fn scrub_clipboard_now(app: &AppHandle) -> ClipboardScrub {
    let st = state::state(app);
    // Every press it may cover came before the clipboard is read; a press still waiting for
    // the window is not one of them.
    let press = st.presses.covered();
    let s = st.settings();
    let engine = st.engines.get(s.strip_invisible);
    let r = clipscrub::scrub(
        &*st.platform.clipboard,
        &engine,
        s.sensitivity,
        s.pii,
        s.strip_invisible,
    );
    commands::emit_scrub(app, &r, press);
    r
}

fn start_idle_timer(app: AppHandle) {
    std::thread::spawn(move || loop {
        std::thread::sleep(Duration::from_secs(15));
        let st = state::state(&app);
        let minutes = st.settings().auto_wipe_minutes;
        if st.wiper.idle_due(minutes, When::now()) {
            state::wipe(&app, WipeReason::Idle);
        }
    });
}

/// Validates, applies and stores new settings. The hotkey changes first: if another app holds
/// the new key, the old one stays registered and nothing else changes. Where the desktop binds
/// the key (the portal) and refuses the new one, nothing else changes either, and no hotkey is
/// set until another one is picked. The same key set again while it does not work is
/// registered again ([`needs_registration`]).
pub fn apply_settings(app: &AppHandle, incoming: Settings) -> Result<Settings, String> {
    change_settings(app, |_| incoming)
}

/// Every settings change goes through here: `change` gets the current settings and returns
/// the new ones. One lock is held from reading the current settings to storing the new ones,
/// so changes from the UI and the tray never interleave. Never call this on the main thread:
/// registering a hotkey waits for the main thread while holding the lock.
fn change_settings(
    app: &AppHandle,
    change: impl FnOnce(&Settings) -> Settings,
) -> Result<Settings, String> {
    let st = state::state(app);
    let _one_at_a_time = st.settings_change.lock().unwrap_or_else(|e| e.into_inner());
    let prev = st.settings();
    let os = st.platform.os;
    let next = change(&prev)
        .validated(os)
        .map_err(|e| e.to_string())?
        .without_unsupported(st.platform.shield);

    let active = st.hotkey_active.load(Ordering::SeqCst);
    if needs_registration(&prev, &next, active) {
        let new_hk = Hotkey::parse(&next.hotkey, os).map_err(|e| e.to_string())?;
        let old = Hotkey::parse(&prev.hotkey, os).ok();
        // The last registration asked for decides whether a key is held afterwards: the new
        // one, or after a refusal the old one asked for again (which may fail too).
        let held = std::cell::Cell::new(false);
        let register = |h: &Hotkey| {
            held.set(st.platform.hotkey.register(app, h).is_ok());
            held.get()
        };
        let unregister = |h: &Hotkey| st.platform.hotkey.unregister(app, h);
        let refused = if st.platform.hotkey.mode() == HotkeyMode::Portal {
            // A refusal leaves no key: the old one ended with its session when it was unbound.
            (!hotkey::rebind(old.as_ref(), &new_hk, register, unregister))
                .then(|| hotkey::refusal(os, &next.hotkey, true, None))
        } else {
            // The old key comes back unless it could not be registered again (another app
            // held it at start and still does).
            (!hotkey::replace_registration(old.as_ref(), &new_hk, register, unregister)).then(
                || {
                    let kept = held.get().then_some(prev.hotkey.as_str());
                    hotkey::refusal(os, &next.hotkey, false, kept)
                },
            )
        };
        set_hotkey_active(app, held.get(), None);
        if let Some(refused) = refused {
            return Err(refused);
        }
    }
    if st.platform.shield && next.content_protection != prev.content_protection {
        if let Some(w) = app.get_webview_window(MAIN) {
            let _ = w.set_content_protected(next.content_protection);
        }
        tray::set_shield_checked(app, next.content_protection);
    }
    if st.engines.set_profile(Profile::of(&next)) {
        // Build the new engine in the background. The old engines are dropped now, so a scan
        // that comes first builds the new one itself.
        let warm = st.clone();
        let strip = next.strip_invisible;
        std::thread::spawn(move || {
            warm.engines.get(strip);
        });
    }
    // The settings apply all the same; the user hears once per run that they will not last.
    if st.store_settings(next.clone()).is_err()
        && !st.save_failed_shown.swap(true, Ordering::SeqCst)
    {
        notify(app, NOT_SAVED);
        commands::post_status(app, Some(Notice::SettingsNotSaved));
    }
    Ok(next)
}

/// Whether a settings change registers the hotkey: a new key, or the same key set again (the
/// settings come back unchanged) while it does not work: the desktop dropped it, refused it, or
/// another app held it at start. Any other change leaves a key that does not work alone, so it
/// never fails with a hotkey refusal or brings up the desktop's shortcut dialog.
fn needs_registration(prev: &Settings, next: &Settings, active: bool) -> bool {
    next.hotkey != prev.hotkey || (!active && next == prev)
}

/// Settings the disk refused.
const NOT_SAVED: &str = "Settings could not be saved to disk. They hold until Redactor closes.";

/// The tray's shield toggle: same path as Settings, then tell the UI. The toggle reads the
/// current value under the same lock that stores the new one, so quick clicks never get lost.
pub fn toggle_shield(app: &AppHandle) {
    let toggled = change_settings(app, |prev| {
        let mut s = prev.clone();
        s.content_protection = !s.content_protection;
        s
    });
    if let Ok(applied) = toggled {
        let _ = app.emit("settings-changed", applied);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn with_hotkey(hotkey: &str) -> Settings {
        Settings {
            hotkey: hotkey.into(),
            ..Settings::default()
        }
    }

    /// After the desktop dropped the key (or another app held it at start), Settings asks for
    /// the key again: recording the same key must register it again.
    #[test]
    fn same_key_while_inactive_registers_again() {
        let s = with_hotkey("Ctrl+Alt+R");
        assert!(needs_registration(&s, &s.clone(), false));
    }

    #[test]
    fn same_key_while_active_is_left_alone() {
        let s = with_hotkey("Ctrl+Alt+R");
        assert!(!needs_registration(&s, &s.clone(), true));
    }

    #[test]
    fn a_new_key_registers_whether_or_not_the_old_one_works() {
        let (prev, next) = (with_hotkey("Ctrl+Alt+R"), with_hotkey("Ctrl+Shift+F9"));
        assert!(needs_registration(&prev, &next, true));
        assert!(needs_registration(&prev, &next, false));
    }

    /// Any other change leaves a key that does not work alone: it never fails a theme change
    /// with a hotkey refusal, nor brings up the desktop's shortcut dialog.
    #[test]
    fn another_change_leaves_an_inactive_key_alone() {
        let prev = with_hotkey("Ctrl+Alt+R");
        let next = Settings {
            theme: crate::settings::Theme::Dark,
            ..prev.clone()
        };
        assert!(!needs_registration(&prev, &next, false));
        assert!(!needs_registration(&prev, &next, true));
    }

    #[test]
    fn only_the_app_s_own_origin_may_load() {
        let all = [Os::Windows, Os::Mac, Os::Linux];
        let table: [(&str, &[Os]); 14] = [
            ("tauri://localhost/index.html", &all),
            ("isolation://localhost/", &all),
            // Only WebView2 serves the app from this host, and without a port.
            ("http://tauri.localhost/index.html", &[Os::Windows]),
            ("http://isolation.localhost/", &[Os::Windows]),
            ("http://tauri.localhost:8080/", &[]),
            ("http://isolation.localhost:1/", &[]),
            // `useHttpsScheme` is off: the app is never served over https.
            ("https://tauri.localhost/", &[]),
            ("https://isolation.localhost/", &[]),
            ("http://localhost/", &[]),
            ("http://localhost:8080/", &[]),
            ("https://localhost:5173/", &[]),
            ("https://example.com/", &[]),
            ("file:///etc/passwd", &[]),
            ("http://tauri.localhost.example.com/", &[]),
        ];
        for (url, allowed_on) in table {
            let parsed: tauri::Url = url.parse().unwrap();
            for os in all {
                assert_eq!(
                    allowed_origin(&parsed, os),
                    allowed_on.contains(&os),
                    "{url} on {os:?}"
                );
            }
        }
        // The dev server, in debug builds only.
        let dev: tauri::Url = "http://localhost:5173/".parse().unwrap();
        for os in all {
            assert_eq!(allowed_origin(&dev, os), cfg!(debug_assertions), "{os:?}");
        }
    }
}
