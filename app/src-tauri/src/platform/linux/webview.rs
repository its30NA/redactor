//! WebKitGTK settings Tauri does not expose: no DNS prefetching, WebRTC, camera or microphone,
//! hyperlink auditing (ping), page cache, WebGL, WebAudio, back/forward swipe, or windows opened
//! by script; developer extras only in debug builds; no default context menu (as on Windows).

use tauri::WebviewWindow;
use webkit2gtk::glib::{self, prelude::ObjectExt};
use webkit2gtk::{Settings, SettingsExt, WebViewExt};

use crate::first_frame::DesktopTheme;
use crate::platform::WebviewHardening;

/// Turns off what the app does not use. Every setter exists in WebKitGTK 2.40 and later.
pub fn harden_settings(s: &Settings) {
    s.set_enable_dns_prefetching(false);
    s.set_enable_webrtc(false);
    s.set_enable_media_stream(false);
    // Newer WebKitGTK (2.52 here) ignores this setting, marks it deprecated, and warns on
    // every call; there the app's CSP is what keeps `<a ping>` from reaching anything.
    if !retired(s, "enable-hyperlink-auditing") {
        s.set_enable_hyperlink_auditing(false);
    }
    s.set_enable_page_cache(false);
    s.set_enable_webgl(false);
    s.set_enable_webaudio(false);
    s.set_enable_back_forward_navigation_gestures(false);
    s.set_javascript_can_open_windows_automatically(false);
    s.set_enable_developer_extras(cfg!(debug_assertions));
}

/// True when this WebKitGTK marks the setting `name` deprecated (it then ignores it).
fn retired(s: &Settings, name: &str) -> bool {
    s.find_property(name)
        .is_none_or(|p| p.flags().contains(glib::ParamFlags::DEPRECATED))
}

/// The WebKitGTK half of the Linux platform.
pub struct WebKitHardening;

impl WebviewHardening for WebKitHardening {
    fn harden(&self, window: &WebviewWindow) {
        // Tauri runs the closure on the GTK main thread, where the view lives.
        let _ = window.with_webview(|wv| {
            let view = wv.inner();
            if let Some(settings) = WebViewExt::settings(&view) {
                harden_settings(&settings);
            }
            // `true` means handled: WebKit shows no menu of its own.
            view.connect_context_menu(|_, _, _, _| true);
        });
    }

    /// GTK's settings, as WebKitGTK reads them for `prefers-color-scheme`. Not the window's
    /// theme: tao takes that from the portal alone and says Light when the portal has no
    /// Settings (WSLg, many window managers), while `GTK_THEME`, a `-dark` theme or prefer-dark
    /// in settings.ini still turn the page dark (F16b). Read after the window is built, so
    /// tao's copy of the portal's choice into prefer-dark is in.
    fn desktop_theme(&self, _window: &WebviewWindow) -> Option<DesktopTheme> {
        use gtk::prelude::GtkSettingsExt;
        // Settings::default() panics off the GTK main thread; the setup hook runs on it.
        if !gtk::is_initialized_main_thread() {
            return None;
        }
        let settings = gtk::Settings::default()?;
        let gtk_theme = std::env::var("GTK_THEME").ok();
        Some(from_gtk(
            settings.is_gtk_application_prefer_dark_theme(),
            gtk_theme.as_deref(),
            settings.gtk_theme_name().as_deref(),
        ))
    }
}

/// What WebKitGTK (GTK 3) tells the page, in its order: GTK's prefer-dark setting; else
/// `GTK_THEME` when set (name ending `-dark`, `-Dark` or `:dark`); else the theme name.
fn from_gtk(
    prefer_dark: bool,
    gtk_theme_env: Option<&str>,
    theme_name: Option<&str>,
) -> DesktopTheme {
    let dark_name = |n: &str| n.ends_with("-dark") || n.ends_with("-Dark");
    let dark = prefer_dark
        || match gtk_theme_env {
            Some(env) => dark_name(env) || env.ends_with(":dark"),
            None => theme_name.is_some_and(dark_name),
        };
    if dark {
        DesktopTheme::Dark
    } else {
        DesktopTheme::Light
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gtk_prefer_dark_wins_as_in_webkit() {
        let dark = Some(DesktopTheme::Dark);
        assert_eq!(Some(from_gtk(true, None, Some("Adwaita"))), dark);
        assert_eq!(Some(from_gtk(true, Some("Adwaita:light"), None)), dark);
    }

    #[test]
    fn gtk_theme_env_decides_when_set_as_in_webkit() {
        use DesktopTheme::{Dark, Light};
        // The AppImage's GTK hook sets GTK_THEME=Adwaita:<light|dark>.
        assert_eq!(from_gtk(false, Some("Adwaita:dark"), Some("Adwaita")), Dark);
        assert_eq!(
            from_gtk(false, Some("Adwaita:light"), Some("Adwaita-dark")),
            Light
        );
        assert_eq!(from_gtk(false, Some("Arc-Dark"), None), Dark);
    }

    #[test]
    fn gtk_theme_name_decides_last() {
        use DesktopTheme::{Dark, Light};
        assert_eq!(from_gtk(false, None, Some("Adwaita-dark")), Dark);
        // WSLg: no portal, no settings.ini, gsettings default.
        assert_eq!(from_gtk(false, None, Some("Adwaita")), Light);
        assert_eq!(from_gtk(false, None, None), Light);
    }
}
