use gtk::prelude::*;
use gtk::{gio, glib};
use ksni::blocking::TrayMethods;
use ksni::menu::StandardItem;
use std::fs::DirBuilder;
use std::os::unix::fs::DirBuilderExt;
use url::Url;
use webkit2gtk::{
    CookieManagerExt, CookiePersistentStorage, NavigationPolicyDecision,
    NavigationPolicyDecisionExt, NavigationType, NotificationPermissionRequest,
    PermissionRequestExt, PolicyDecisionExt, PolicyDecisionType, SettingsExt, URIRequestExt,
    UserContentInjectedFrames, UserContentManagerExt, UserMediaPermissionRequest, UserScript,
    UserScriptInjectionTime, UserStyleLevel, UserStyleSheet, WebContext, WebContextExt, WebView,
    WebViewExt, WebsiteDataManager, WebsiteDataManagerExt,
};

#[derive(Clone, Copy)]
enum WebApp {
    WhatsApp,
    YouTubeMusic,
}

impl WebApp {
    fn key(self) -> &'static str {
        match self {
            Self::WhatsApp => "whatsapp",
            Self::YouTubeMusic => "youtube-music",
        }
    }

    fn id(self) -> &'static str {
        match self {
            Self::WhatsApp => "org.doty.Wabi.WhatsApp",
            Self::YouTubeMusic => "org.doty.Wabi.YouTubeMusic",
        }
    }

    fn title(self) -> &'static str {
        match self {
            Self::WhatsApp => "WhatsApp",
            Self::YouTubeMusic => "YouTube Music",
        }
    }

    fn host(self) -> &'static str {
        match self {
            Self::WhatsApp => "web.whatsapp.com",
            Self::YouTubeMusic => "music.youtube.com",
        }
    }

    fn icon(self) -> &'static str {
        match self {
            Self::WhatsApp => "whatsapp",
            Self::YouTubeMusic => "youtube-music",
        }
    }
}

#[derive(Clone, Copy)]
enum TrayAction {
    Show,
    Quit,
}

struct AppTray {
    app: WebApp,
    actions: async_channel::Sender<TrayAction>,
}

impl ksni::Tray for AppTray {
    fn id(&self) -> String {
        format!("wabi-{}", self.app.key())
    }

    fn title(&self) -> String {
        self.app.title().into()
    }

    fn icon_name(&self) -> String {
        self.app.icon().into()
    }

    fn activate(&mut self, _: i32, _: i32) {
        let _ = self.actions.try_send(TrayAction::Show);
    }

    fn menu(&self) -> Vec<ksni::MenuItem<Self>> {
        [("Open", TrayAction::Show), ("Quit", TrayAction::Quit)]
            .into_iter()
            .map(|(label, action)| {
                StandardItem {
                    label: format!("{label} {}", self.app.title()),
                    activate: Box::new(move |tray: &mut Self| {
                        let _ = tray.actions.try_send(action);
                    }),
                    ..Default::default()
                }
                .into()
            })
            .collect()
    }
}

fn main() -> glib::ExitCode {
    let args: Vec<_> = std::env::args().collect();
    let app = match args.get(1).map(String::as_str) {
        Some("whatsapp") => WebApp::WhatsApp,
        Some("youtube-music") => WebApp::YouTubeMusic,
        _ => return usage(),
    };
    let mode = match args.get(2..).unwrap_or_default() {
        [] => "show",
        [flag] if flag == "--background" => "background",
        _ => return usage(),
    };

    // GTK 3 uses the program name for the Wayland toplevel's app ID.
    glib::set_prgname(Some(app.id()));
    let application =
        gtk::Application::new(Some(app.id()), gio::ApplicationFlags::HANDLES_COMMAND_LINE);
    application.connect_command_line(move |application, command| {
        let background = command
            .arguments()
            .get(1)
            .is_some_and(|arg| arg == "background");
        if let Some(window) = application.windows().first() {
            if !background {
                window.present();
            }
            return glib::ExitCode::SUCCESS;
        }
        match start(application, app, background) {
            Ok(()) => glib::ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("{}: {error}", app.title());
                glib::ExitCode::FAILURE
            }
        }
    });
    application.run_with_args(&[args[0].as_str(), mode])
}

fn usage() -> glib::ExitCode {
    eprintln!("Usage: wabi-webapp whatsapp|youtube-music [--background]");
    glib::ExitCode::FAILURE
}

fn start(
    application: &gtk::Application,
    app: WebApp,
    background: bool,
) -> Result<(), Box<dyn std::error::Error>> {
    let (actions, inbox) = async_channel::bounded(16);
    let tray = AppTray { app, actions }
        .assume_sni_available(true)
        .spawn()?;
    let data = glib::user_data_dir().join("wabi/webapps").join(app.key());
    let cache = glib::user_cache_dir().join("wabi/webapps").join(app.key());
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&data)?;
    let cookies = data.join("cookies.sqlite");
    let manager = WebsiteDataManager::builder()
        .base_data_directory(data.to_str().ok_or("Invalid data directory")?)
        .base_cache_directory(cache.to_str().ok_or("Invalid cache directory")?)
        .build();
    manager
        .cookie_manager()
        .ok_or("WebKit could not create a cookie store")?
        .set_persistent_storage(
            cookies.to_str().ok_or("Invalid cookie store path")?,
            CookiePersistentStorage::Sqlite,
        );
    let context = WebContext::with_website_data_manager(&manager);
    context.set_sandbox_enabled(true);
    let view = WebView::with_context(&context);
    let window = gtk::ApplicationWindow::builder()
        .application(application)
        .title(app.title())
        .icon_name(app.icon())
        .default_width(1050)
        .default_height(710)
        .build();
    let header = gtk::HeaderBar::builder()
        .title(app.title())
        .show_close_button(true)
        .build();
    window.set_titlebar(Some(&header));
    window.add(&view);
    header.show_all();
    view.show();

    window.connect_delete_event(|window, _| {
        window.hide();
        glib::Propagation::Stop
    });
    configure_view(&view, &window, app);

    let window_ref = window.downgrade();
    let application_ref = application.downgrade();
    glib::MainContext::default().spawn_local(async move {
        let _tray = tray;
        while let Ok(action) = inbox.recv().await {
            match action {
                TrayAction::Show => {
                    if let Some(window) = window_ref.upgrade() {
                        window.present();
                    }
                }
                TrayAction::Quit => {
                    if let Some(application) = application_ref.upgrade() {
                        application.quit();
                    }
                    break;
                }
            }
        }
    });

    view.load_uri(&format!("https://{}/", app.host()));
    if !background {
        window.present();
    }
    Ok(())
}

fn configure_view(view: &WebView, window: &gtk::ApplicationWindow, app: WebApp) {
    if let Some(settings) = WebViewExt::settings(view) {
        // Both websites check the browser's user agent before serving the app.
        // Use a Safari identity for Music so YouTube selects its WebKit player.
        settings.set_user_agent(Some(match app {
            WebApp::WhatsApp => "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36",
            WebApp::YouTubeMusic => "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15",
        }));
        if matches!(app, WebApp::WhatsApp) {
            settings.set_enable_media_stream(true);
        }
    }
    if matches!(app, WebApp::WhatsApp)
        && let Some(content) = view.user_content_manager()
    {
        let sites = ["https://web.whatsapp.com/*"];
        if let Some(css) = std::env::var_os("WABI_WHATSAPP_CSS")
            && let Ok(css) = std::fs::read_to_string(css)
        {
            content.add_style_sheet(&UserStyleSheet::new(
                &css,
                UserContentInjectedFrames::TopFrame,
                UserStyleLevel::User,
                &sites,
                &[],
            ));
        }
        content.add_script(&UserScript::new(
            "if (localStorage.getItem('system-theme-mode') !== 'true') {
                localStorage.setItem('system-theme-mode', 'true');
                location.reload();
            }",
            UserContentInjectedFrames::TopFrame,
            UserScriptInjectionTime::Start,
            &sites,
            &[],
        ));
    }

    let window = window.downgrade();
    view.connect_permission_request(move |view, request| {
        let trusted = view
            .uri()
            .and_then(|uri| Url::parse(&uri).ok())
            .is_some_and(|url| url.scheme() == "https" && url.host_str() == Some(app.host()));
        if trusted && request.is::<NotificationPermissionRequest>() {
            request.allow();
            return true;
        }
        if trusted
            && request.is::<UserMediaPermissionRequest>()
            && let Some(window) = window.upgrade().filter(|window| window.is_visible())
        {
            let dialog = gtk::MessageDialog::builder()
                .transient_for(&window)
                .modal(true)
                .message_type(gtk::MessageType::Question)
                .text("Allow access to the microphone or camera?")
                .secondary_text(app.host())
                .build();
            dialog.add_button("Deny", gtk::ResponseType::Reject);
            dialog.add_button("Allow", gtk::ResponseType::Accept);
            dialog.set_default_response(gtk::ResponseType::Reject);
            let request = request.clone();
            dialog.connect_response(move |dialog, response| {
                if response == gtk::ResponseType::Accept {
                    request.allow();
                } else {
                    request.deny();
                }
                // The one-shot prompt is finished. Destroying it avoids a second response
                // from the window manager's close request.
                unsafe { dialog.destroy() };
            });
            dialog.show();
            return true;
        }
        request.deny();
        true
    });

    view.connect_decide_policy(move |view, decision, kind| {
        let Some(navigation) = decision.downcast_ref::<NavigationPolicyDecision>() else {
            return false;
        };
        let Some(action) = navigation.navigation_action() else {
            return false;
        };
        if kind != PolicyDecisionType::NewWindowAction
            && action.navigation_type() != NavigationType::LinkClicked
        {
            return false;
        }
        let Some(uri) = action.request().and_then(|request| request.uri()) else {
            return false;
        };
        let Ok(url) = Url::parse(&uri) else {
            decision.ignore();
            return true;
        };
        let internal = url.scheme() == "https"
            && (url.host_str() == Some(app.host())
                || matches!(app, WebApp::YouTubeMusic)
                    && url.host_str() == Some("accounts.google.com"));
        if internal {
            // Same-site popups open in the existing window, keeping its session.
            if kind == PolicyDecisionType::NewWindowAction {
                decision.ignore();
                view.load_uri(&uri);
                return true;
            }
            return false;
        }
        decision.ignore();
        if action.is_user_gesture() && matches!(url.scheme(), "https" | "http" | "mailto") {
            if let Err(error) =
                gio::AppInfo::launch_default_for_uri(&uri, None::<&gio::AppLaunchContext>)
            {
                eprintln!("Could not open link: {error}");
            }
        }
        true
    });
}
