// Run by the shell at document start (first_frame.rs `page_os_script`; `__OS__` is this OS's name
// as app_info gives it), before the page's own scripts: the page draws this OS's title bar and keys
// from its first frame, not Windows ones until app_info answers (F19). Read-only, so nothing on the
// page can change it. Tested in app/ui/tests/unit/page-os-script.test.ts.
Object.defineProperty(window, '__REDACTOR_OS__', { value: '__OS__', configurable: true });
