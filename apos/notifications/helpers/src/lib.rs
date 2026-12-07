mod delivery;
mod detect;
mod layout;
mod markup;
mod security;

use std::ffi::{CStr, CString, c_char};
use std::panic::catch_unwind;
use std::ptr;

use serde_json::{Value, json};

fn call(operation: &str, args: &[Value]) -> Value {
    let arg = |index| args.get(index).unwrap_or(&Value::Null);
    let text = |index| arg(index).as_str().unwrap_or_default();
    let flag = |index| arg(index).as_bool().unwrap_or_default();
    match operation {
        "limits" => json!({
            "appName": security::MAX_APP_NAME,
            "summary": security::MAX_SUMMARY,
            "body": security::MAX_BODY,
            "actions": security::MAX_ACTIONS,
            "actionLabel": security::MAX_ACTION_LABEL,
            "actionId": security::MAX_ACTION_ID,
            "source": security::MAX_SOURCE,
            "codes": security::MAX_CODES,
        }),
        "bounded" => json!(security::bounded(
            text(0),
            arg(1).as_u64().unwrap_or_default() as usize
        )),
        "httpUrl" => json!(security::http_url(text(0)).unwrap_or_default()),
        "externalUrl" => json!(security::external_url(text(0)).unwrap_or_default()),
        "glyph" => json!(security::glyph(text(0))),
        "imagePath" => json!(security::image_path(text(0)).unwrap_or_default()),
        "imageUrl" => json!(security::image_url(text(0)).unwrap_or_default()),
        "execArgv" => json!(security::exec_argv(arg(0))),
        "execActions" => json!(security::exec_actions(arg(0))),
        "render" => json!(markup::render(text(0))),
        "oneLine" => json!(markup::one_line(text(0))),
        "identify" => markup::identify(text(0), text(1), text(2)),
        "regroup" => json!(markup::regroup(text(0), text(1), text(2))),
        "scan" => detect::scan(text(0), text(1)),
        "deeds" => json!(delivery::deeds(text(0), arg(1), arg(2))),
        "isEphemeral" => json!(delivery::is_ephemeral(text(0), flag(1))),
        "quietReason" => json!(delivery::quiet_reason(
            text(0),
            arg(1).as_i64().unwrap_or_default(),
            text(2),
            flag(3),
            flag(4)
        )),
        "summaryStartsWithGlyph" => json!(delivery::summary_starts_with_glyph(text(0))),
        "layout" => {
            let rows: Vec<layout::Card> =
                serde_json::from_value(arg(0).clone()).unwrap_or_default();
            layout::compute(&rows, flag(1), arg(2).as_str())
        }
        _ => Value::Null,
    }
}

/// # Safety
/// Both arguments must point to NUL-terminated strings for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn apos_notification_call(
    operation: *const c_char,
    args: *const c_char,
) -> *mut c_char {
    catch_unwind(|| {
        if operation.is_null() || args.is_null() {
            return None;
        }
        let operation = unsafe { CStr::from_ptr(operation) }.to_str().ok()?;
        let args: Vec<Value> =
            serde_json::from_slice(unsafe { CStr::from_ptr(args) }.to_bytes()).ok()?;
        CString::new(call(operation, &args).to_string())
            .ok()
            .map(CString::into_raw)
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// The pointer must be null or the result of a call that has yet to be freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn apos_notification_free(result: *mut c_char) {
    if !result.is_null() {
        drop(unsafe { CString::from_raw(result) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_urls_and_image_paths() {
        assert_eq!(
            call("httpUrl", &[json!("HTTPS://Example.Org.:0443?a=b")]),
            "https://example.org:443?a=b"
        );
        for url in [
            "https://good.example@bad.example/",
            "http://127.0.0.1",
            "https://example.org/%255c",
            "https://example.org/%0a",
            "https://example.org/%",
            "javascript:alert(0)",
        ] {
            assert_eq!(call("externalUrl", &[json!(url)]), "", "{url}");
        }
        assert_eq!(
            call("imageUrl", &[json!("file:///tmp/an%20image.png")]),
            "file:///tmp/an%20image.png"
        );
        for path in [
            "/proc/self/status",
            "file:///tmp/%2e%2e/secret",
            "file://remote/tmp/a",
            "/var/run/system/thing",
        ] {
            assert_eq!(call("imagePath", &[json!(path)]), "", "{path}");
        }
    }

    #[test]
    fn validates_command_vectors_and_labels() {
        assert_eq!(
            call("execArgv", &[json!(["app", "argument with spaces"])]),
            json!(["app", "argument with spaces"])
        );
        for input in [
            json!([]),
            json!(["-arg"]),
            json!(["app", "bad\0value"]),
            json!([1]),
            json!("app --flag"),
        ] {
            assert_eq!(call("execArgv", &[input]), Value::Null);
        }
        assert_eq!(
            call(
                "execActions",
                &[json!(r#"[{"label":"Open","argv":["app"]}]"#)]
            ),
            json!([{"label":"Open","argv":["app"]}])
        );
    }

    #[test]
    fn sanitizes_markup_and_detects_notification_metadata() {
        assert_eq!(
            call(
                "render",
                &[json!("&lt;em&gt;hello&lt;/em&gt;\n<img src=x>")]
            ),
            "<i>hello</i><br/>&lt;img src=x&gt;"
        );
        assert_eq!(
            call(
                "render",
                &[json!("<a href=\"javascript:bad\">safe label</a>")]
            ),
            "safe label"
        );
        assert_eq!(
            call(
                "identify",
                &[
                    json!("Firefox"),
                    json!("New mail"),
                    json!("<a href=\"https://example.org\">example.org</a> message")
                ]
            ),
            json!({"source":"example.org","summary":"New mail","body":"message"})
        );
        for (url, label, expected, group) in [
            (
                "https://web.whatsapp.com/",
                "web.whatsapp.com",
                "WhatsApp",
                "web:whatsapp",
            ),
            (
                "https://gemini.google.com/",
                "gemini.google.com",
                "Gemini",
                "web:gemini",
            ),
            (
                "https://chatgpt.com/",
                "chatgpt.com",
                "ChatGPT",
                "web:chatgpt",
            ),
            (
                "https://music.youtube.com/",
                "music.youtube.com",
                "YouTube Music",
                "web:youtube-music",
            ),
            ("https://x.com/", "x.com", "X", "web:x"),
        ] {
            let identified = call(
                "identify",
                &[
                    json!("Helium"),
                    json!("Ping"),
                    json!(format!("<a href=\"{url}\">{label}</a>\n\nhi")),
                ],
            );
            assert_eq!(identified["source"], expected);
            assert_eq!(identified["body"], "hi");
            assert_eq!(
                call("regroup", &[json!("Helium"), json!(expected), json!("k1")]),
                group
            );
        }
        assert_eq!(
            call(
                "scan",
                &[
                    json!("Verification code"),
                    json!("A-12 345. https://example.org/path.")
                ]
            ),
            json!({"code":"12345","codes":"12345","link":"https://example.org/path"})
        );
        assert_eq!(
            call(
                "scan",
                &[json!("Visual Studio Code"), json!("Version 1234")]
            )["code"],
            ""
        );
    }

    #[test]
    fn preserves_deck_geometry_and_quiet_bypasses() {
        let rows = json!([
            {"key":"a","group":"group","height":50,"width":200},
            {"key":"b","group":"group","height":60,"width":210},
            {"key":"c","group":"group","height":70,"width":220},
            {"key":"d","group":"group","height":80,"width":230}
        ]);
        let stacked = call("layout", &[rows.clone(), json!(false)]);
        assert_eq!(stacked["placements"]["b"]["y"], 8.0);
        assert_eq!(stacked["placements"]["d"]["hidden"], true);
        assert_eq!(stacked["height"], 66.0);
        let open = call("layout", &[rows, json!(true), json!("group")]);
        assert_eq!(open["height"], 278.0);
        assert_eq!(open["width"], 230.0);
        assert_eq!(
            call(
                "quietReason",
                &[
                    json!("notify-send"),
                    json!(2),
                    json!(""),
                    json!(true),
                    json!(false)
                ]
            ),
            ""
        );
        assert_eq!(
            call(
                "quietReason",
                &[
                    json!("mail"),
                    json!(1),
                    json!(""),
                    json!(false),
                    json!(true)
                ]
            ),
            "fullscreen"
        );
    }
}
