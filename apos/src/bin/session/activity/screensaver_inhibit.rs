use std::collections::HashMap;
use std::env;
use std::fs;
use std::io::{self, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

const WELL_KNOWN_NAME: &str = "org.freedesktop.ScreenSaver";
const MAX_INHIBITORS: usize = 256;
const MAX_TEXT: usize = 512;

const DBUS_PATH: &str = "/org/freedesktop/DBus";
const DBUS_IFACE: &str = "org.freedesktop.DBus";

const PATHS: &[&str] = &["/org/freedesktop/ScreenSaver", "/ScreenSaver"];
const SCREENSAVER_IFACE: &str = "org.freedesktop.ScreenSaver";
const INTROSPECTABLE_IFACE: &str = "org.freedesktop.DBus.Introspectable";
const PEER_IFACE: &str = "org.freedesktop.DBus.Peer";

const INTROSPECTION_XML: &str = r#"<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
"http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>
  <interface name="org.freedesktop.ScreenSaver">
    <method name="Inhibit">
      <arg name="application_name" type="s" direction="in"/>
      <arg name="reason_for_inhibit" type="s" direction="in"/>
      <arg name="cookie" type="u" direction="out"/>
    </method>
    <method name="UnInhibit">
      <arg name="cookie" type="u" direction="in"/>
    </method>
  </interface>
  <interface name="org.freedesktop.DBus.Introspectable">
    <method name="Introspect">
      <arg name="xml_data" type="s" direction="out"/>
    </method>
  </interface>
  <interface name="org.freedesktop.DBus.Peer">
    <method name="Ping"/>
  </interface>
</node>"#;

static RUNNING: AtomicBool = AtomicBool::new(true);

extern "C" fn handle_signal(_sig: libc::c_int) {
    RUNNING.store(false, Ordering::SeqCst);
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Inhibitor {
    app: String,
    reason: String,
    owner: String,
}

#[derive(Default)]
struct InhibitState {
    inhibitors: HashMap<u32, Inhibitor>,
    next_cookie: u32,
}

impl InhibitState {
    fn new(seed: u32) -> Self {
        Self {
            inhibitors: HashMap::new(),
            next_cookie: if seed == 0 { 1 } else { seed },
        }
    }

    fn allocate_cookie(&mut self) -> u32 {
        loop {
            let c = self.next_cookie;
            self.next_cookie = if self.next_cookie == u32::MAX {
                1
            } else {
                self.next_cookie + 1
            };
            if c != 0 && !self.inhibitors.contains_key(&c) {
                return c;
            }
        }
    }

    fn add(&mut self, app: &str, reason: &str, owner: &str) -> Result<u32, &'static str> {
        if self.inhibitors.len() >= MAX_INHIBITORS {
            return Err("too many outstanding inhibits");
        }
        let cookie = self.allocate_cookie();
        self.inhibitors.insert(
            cookie,
            Inhibitor {
                app: sanitize_text(app),
                reason: sanitize_text(reason),
                owner: owner.to_string(),
            },
        );
        Ok(cookie)
    }

    fn remove(&mut self, cookie: u32, caller: &str) -> bool {
        let matches_owner = self
            .inhibitors
            .get(&cookie)
            .is_some_and(|entry| entry.owner == caller);
        if matches_owner {
            self.inhibitors.remove(&cookie);
            return true;
        }
        false
    }

    fn remove_owner(&mut self, owner: &str) -> bool {
        let before = self.inhibitors.len();
        self.inhibitors.retain(|_, entry| entry.owner != owner);
        self.inhibitors.len() != before
    }

    fn is_active(&self) -> bool {
        !self.inhibitors.is_empty()
    }

    fn summary_why(&self) -> String {
        let mut apps: Vec<&str> = Vec::new();
        for entry in self.inhibitors.values() {
            if !entry.app.is_empty() && !apps.contains(&entry.app.as_str()) {
                apps.push(entry.app.as_str());
                if apps.len() >= 3 {
                    break;
                }
            }
        }
        if apps.is_empty() {
            "ScreenSaver inhibit active".to_string()
        } else {
            format!("ScreenSaver inhibit: {}", apps.join(", "))
        }
    }
}

fn sanitize_text(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_control() || *c == ' ')
        .take(MAX_TEXT)
        .collect()
}

struct InhibitorLock {
    child: Option<Child>,
}

impl InhibitorLock {
    fn new() -> Self {
        Self { child: None }
    }

    fn sync(&mut self, should_hold: bool, why: &str) {
        if should_hold {
            if let Some(child) = &mut self.child {
                if let Ok(None) = child.try_wait() {
                    return;
                }
                self.child = None;
            }
            match Command::new("systemd-inhibit")
                .args([
                    "--what=idle",
                    "--mode=block",
                    "--who=Apostrophe",
                    &format!("--why={}", why),
                    "cat",
                ])
                .stdin(Stdio::piped())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
            {
                Ok(child) => self.child = Some(child),
                Err(err) => eprintln!("screensaver_inhibit: failed to spawn systemd-inhibit: {err}"),
            }
        } else {
            self.release();
        }
    }

    fn release(&mut self) {
        if let Some(mut child) = self.child.take() {
            drop(child.stdin.take());
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

impl Drop for InhibitorLock {
    fn drop(&mut self) {
        self.release();
    }
}

// --- Minimal D-Bus wire codec (spec 1.0, little-endian output, LE/BE input) ---

#[derive(Debug)]
struct DbusMessage {
    msg_type: u8,
    serial: u32,
    path: String,
    interface: String,
    member: String,
    error_name: String,
    reply_serial: u32,
    sender: String,
    signature: String,
    body: Vec<u8>,
    little_endian: bool,
}

fn pad_to(buf: &mut Vec<u8>, align: usize) {
    let rem = buf.len() % align;
    if rem != 0 {
        buf.resize(buf.len() + (align - rem), 0);
    }
}

fn write_string(buf: &mut Vec<u8>, s: &str) {
    pad_to(buf, 4);
    let bytes = s.as_bytes();
    buf.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
    buf.extend_from_slice(bytes);
    buf.push(0);
}

fn write_signature(buf: &mut Vec<u8>, sig: &str) {
    let bytes = sig.as_bytes();
    buf.push(bytes.len() as u8);
    buf.extend_from_slice(bytes);
    buf.push(0);
}

fn push_header_field_str(fields: &mut Vec<u8>, code: u8, var_type: &str, value: &str) {
    pad_to(fields, 8);
    fields.push(code);
    write_signature(fields, var_type);
    write_string(fields, value);
}

fn push_header_field_u32(fields: &mut Vec<u8>, code: u8, value: u32) {
    pad_to(fields, 8);
    fields.push(code);
    write_signature(fields, "u");
    pad_to(fields, 4);
    fields.extend_from_slice(&value.to_le_bytes());
}

struct OutgoingMessage<'a> {
    msg_type: u8,
    serial: u32,
    path: Option<&'a str>,
    interface: Option<&'a str>,
    member: Option<&'a str>,
    error_name: Option<&'a str>,
    reply_serial: Option<u32>,
    destination: Option<&'a str>,
    signature: Option<&'a str>,
    body: &'a [u8],
}

fn build_message(out: OutgoingMessage<'_>) -> Vec<u8> {
    let mut fields = Vec::new();
    if let Some(p) = out.path {
        push_header_field_str(&mut fields, 1, "o", p);
    }
    if let Some(i) = out.interface {
        push_header_field_str(&mut fields, 2, "s", i);
    }
    if let Some(m) = out.member {
        push_header_field_str(&mut fields, 3, "s", m);
    }
    if let Some(e) = out.error_name {
        push_header_field_str(&mut fields, 4, "s", e);
    }
    if let Some(r) = out.reply_serial {
        push_header_field_u32(&mut fields, 5, r);
    }
    if let Some(d) = out.destination {
        push_header_field_str(&mut fields, 6, "s", d);
    }
    if let Some(sig) = out.signature
        && !sig.is_empty()
    {
        pad_to(&mut fields, 8);
        fields.push(8);
        write_signature(&mut fields, "g");
        write_signature(&mut fields, sig);
    }

    let mut msg = Vec::with_capacity(16 + fields.len() + 8 + out.body.len());
    msg.push(b'l');
    msg.push(out.msg_type);
    msg.push(0); // flags
    msg.push(1); // version
    msg.extend_from_slice(&(out.body.len() as u32).to_le_bytes());
    msg.extend_from_slice(&out.serial.to_le_bytes());
    msg.extend_from_slice(&(fields.len() as u32).to_le_bytes());
    msg.extend_from_slice(&fields);
    pad_to(&mut msg, 8);
    msg.extend_from_slice(out.body);
    msg
}

struct Cursor<'a> {
    data: &'a [u8],
    pos: usize,
    le: bool,
}

impl<'a> Cursor<'a> {
    fn new(data: &'a [u8], le: bool) -> Self {
        Self { data, pos: 0, le }
    }

    fn align(&mut self, a: usize) -> io::Result<()> {
        let rem = self.pos % a;
        if rem != 0 {
            let step = a - rem;
            if self.pos + step > self.data.len() {
                return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "align eof"));
            }
            self.pos += step;
        }
        Ok(())
    }

    fn read_u8(&mut self) -> io::Result<u8> {
        if self.pos >= self.data.len() {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "u8 eof"));
        }
        let b = self.data[self.pos];
        self.pos += 1;
        Ok(b)
    }

    fn read_u32(&mut self) -> io::Result<u32> {
        self.align(4)?;
        if self.pos + 4 > self.data.len() {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "u32 eof"));
        }
        let bytes: [u8; 4] = self.data[self.pos..self.pos + 4].try_into().unwrap();
        self.pos += 4;
        Ok(if self.le {
            u32::from_le_bytes(bytes)
        } else {
            u32::from_be_bytes(bytes)
        })
    }

    fn read_string(&mut self) -> io::Result<String> {
        let len = self.read_u32()? as usize;
        if self.pos + len + 1 > self.data.len() {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "str eof"));
        }
        let s = String::from_utf8_lossy(&self.data[self.pos..self.pos + len]).into_owned();
        self.pos += len + 1;
        Ok(s)
    }

    fn read_signature(&mut self) -> io::Result<String> {
        let len = self.read_u8()? as usize;
        if self.pos + len + 1 > self.data.len() {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "sig eof"));
        }
        let s = String::from_utf8_lossy(&self.data[self.pos..self.pos + len]).into_owned();
        self.pos += len + 1;
        Ok(s)
    }

    fn skip_variant_value(&mut self, sig: &str) -> io::Result<()> {
        match sig {
            "s" | "o" => {
                let _ = self.read_string()?;
            }
            "u" | "i" => {
                let _ = self.read_u32()?;
            }
            "y" => {
                let _ = self.read_u8()?;
            }
            "g" => {
                let _ = self.read_signature()?;
            }
            _ => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    format!("unsupported variant sig: {sig}"),
                ));
            }
        }
        Ok(())
    }
}

fn read_u32_slice(bytes: &[u8], le: bool) -> u32 {
    let arr: [u8; 4] = bytes[0..4].try_into().unwrap();
    if le {
        u32::from_le_bytes(arr)
    } else {
        u32::from_be_bytes(arr)
    }
}

fn read_message<R: Read>(reader: &mut R) -> io::Result<DbusMessage> {
    let mut fixed = [0u8; 16];
    reader.read_exact(&mut fixed)?;
    let le = match fixed[0] {
        b'l' => true,
        b'B' => false,
        other => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!("bad dbus endian byte: {other}"),
            ));
        }
    };
    let msg_type = fixed[1];
    let body_len = read_u32_slice(&fixed[4..8], le) as usize;
    let serial = read_u32_slice(&fixed[8..12], le);
    let fields_len = read_u32_slice(&fixed[12..16], le) as usize;

    if fields_len > 16 * 1024 * 1024 || body_len > 64 * 1024 * 1024 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "oversized dbus frame",
        ));
    }

    let padded_fields_len = (fields_len + 7) & !7;
    let mut fields_buf = vec![0u8; padded_fields_len];
    reader.read_exact(&mut fields_buf)?;

    let mut body = vec![0u8; body_len];
    reader.read_exact(&mut body)?;

    let mut msg = DbusMessage {
        msg_type,
        serial,
        path: String::new(),
        interface: String::new(),
        member: String::new(),
        error_name: String::new(),
        reply_serial: 0,
        sender: String::new(),
        signature: String::new(),
        body,
        little_endian: le,
    };

    let mut cur = Cursor::new(&fields_buf[..fields_len], le);
    while cur.pos < fields_len {
        cur.align(8)?;
        if cur.pos >= fields_len {
            break;
        }
        let code = cur.read_u8()?;
        let sig = cur.read_signature()?;
        match (code, sig.as_str()) {
            (1, "o") => msg.path = cur.read_string()?,
            (2, "s") => msg.interface = cur.read_string()?,
            (3, "s") => msg.member = cur.read_string()?,
            (4, "s") => msg.error_name = cur.read_string()?,
            (5, "u") => msg.reply_serial = cur.read_u32()?,
            (7, "s") => msg.sender = cur.read_string()?,
            (8, "g") => msg.signature = cur.read_signature()?,
            _ => cur.skip_variant_value(&sig)?,
        }
    }

    Ok(msg)
}

fn session_bus_socket_path() -> io::Result<String> {
    if let Ok(addr) = env::var("DBUS_SESSION_BUS_ADDRESS") {
        for part in addr.split(';') {
            if let Some(rest) = part.strip_prefix("unix:") {
                for kv in rest.split(',') {
                    if let Some(path) = kv.strip_prefix("path=") {
                        return Ok(path.to_string());
                    }
                }
            }
        }
    }
    if let Ok(runtime) = env::var("XDG_RUNTIME_DIR") {
        let candidate = format!("{runtime}/bus");
        if fs::metadata(&candidate).is_ok() {
            return Ok(candidate);
        }
    }
    Err(io::Error::new(
        io::ErrorKind::NotFound,
        "No DBUS_SESSION_BUS_ADDRESS unix socket found",
    ))
}

fn authenticate(stream: &mut UnixStream) -> io::Result<()> {
    let uid = unsafe { libc::getuid() };
    let uid_dec = uid.to_string();
    let uid_hex: String = uid_dec.bytes().map(|b| format!("{b:02x}")).collect();

    stream.write_all(b"\0")?;
    let auth_cmd = format!("AUTH EXTERNAL {uid_hex}\r\n");
    stream.write_all(auth_cmd.as_bytes())?;
    stream.flush()?;

    let mut line = Vec::new();
    let mut byte = [0u8; 1];
    loop {
        stream.read_exact(&mut byte)?;
        line.push(byte[0]);
        if line.ends_with(b"\r\n") {
            break;
        }
        if line.len() > 4096 {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "auth line too long"));
        }
    }
    if !line.starts_with(b"OK ") {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!("DBus auth failed: {}", String::from_utf8_lossy(&line)),
        ));
    }

    stream.write_all(b"BEGIN\r\n")?;
    stream.flush()?;
    Ok(())
}

fn next_serial(counter: &mut u32) -> u32 {
    let s = *counter;
    *counter = if *counter == u32::MAX { 1 } else { *counter + 1 };
    s
}

fn wait_for_reply<R: Read>(reader: &mut R, expected_serial: u32) -> io::Result<DbusMessage> {
    loop {
        let msg = read_message(reader)?;
        if (msg.msg_type == 2 || msg.msg_type == 3) && msg.reply_serial == expected_serial {
            return Ok(msg);
        }
    }
}

fn send_dbus_call<R: Read, W: Write>(
    reader: &mut R,
    writer: &mut W,
    serial_ctr: &mut u32,
    member: &str,
    signature: &str,
    body: &[u8],
) -> io::Result<DbusMessage> {
    let serial = next_serial(serial_ctr);
    let packet = build_message(OutgoingMessage {
        msg_type: 1,
        serial,
        path: Some(DBUS_PATH),
        interface: Some(DBUS_IFACE),
        member: Some(member),
        error_name: None,
        reply_serial: None,
        destination: Some(DBUS_IFACE),
        signature: if signature.is_empty() { None } else { Some(signature) },
        body,
    });
    writer.write_all(&packet)?;
    writer.flush()?;
    wait_for_reply(reader, serial)
}

fn reply_error(
    writer: &mut impl Write,
    serial_ctr: &mut u32,
    call: &DbusMessage,
    err_name: &str,
    err_text: &str,
) -> io::Result<()> {
    let mut body = Vec::new();
    write_string(&mut body, err_text);
    let serial = next_serial(serial_ctr);
    let packet = build_message(OutgoingMessage {
        msg_type: 3,
        serial,
        path: None,
        interface: None,
        member: None,
        error_name: Some(err_name),
        reply_serial: Some(call.serial),
        destination: Some(&call.sender),
        signature: Some("s"),
        body: &body,
    });
    writer.write_all(&packet)?;
    writer.flush()
}

fn reply_empty(writer: &mut impl Write, serial_ctr: &mut u32, call: &DbusMessage) -> io::Result<()> {
    let serial = next_serial(serial_ctr);
    let packet = build_message(OutgoingMessage {
        msg_type: 2,
        serial,
        path: None,
        interface: None,
        member: None,
        error_name: None,
        reply_serial: Some(call.serial),
        destination: Some(&call.sender),
        signature: None,
        body: &[],
    });
    writer.write_all(&packet)?;
    writer.flush()
}

fn reply_u32(
    writer: &mut impl Write,
    serial_ctr: &mut u32,
    call: &DbusMessage,
    value: u32,
) -> io::Result<()> {
    let mut body = Vec::new();
    body.extend_from_slice(&value.to_le_bytes());
    let serial = next_serial(serial_ctr);
    let packet = build_message(OutgoingMessage {
        msg_type: 2,
        serial,
        path: None,
        interface: None,
        member: None,
        error_name: None,
        reply_serial: Some(call.serial),
        destination: Some(&call.sender),
        signature: Some("u"),
        body: &body,
    });
    writer.write_all(&packet)?;
    writer.flush()
}

fn reply_string(
    writer: &mut impl Write,
    serial_ctr: &mut u32,
    call: &DbusMessage,
    value: &str,
) -> io::Result<()> {
    let mut body = Vec::new();
    write_string(&mut body, value);
    let serial = next_serial(serial_ctr);
    let packet = build_message(OutgoingMessage {
        msg_type: 2,
        serial,
        path: None,
        interface: None,
        member: None,
        error_name: None,
        reply_serial: Some(call.serial),
        destination: Some(&call.sender),
        signature: Some("s"),
        body: &body,
    });
    writer.write_all(&packet)?;
    writer.flush()
}

fn handle_method_call(
    msg: &DbusMessage,
    state: &mut InhibitState,
    lock: &mut InhibitorLock,
    writer: &mut impl Write,
    serial_ctr: &mut u32,
) -> io::Result<()> {
    if !PATHS.contains(&msg.path.as_str()) {
        return reply_error(
            writer,
            serial_ctr,
            msg,
            "org.freedesktop.DBus.Error.UnknownObject",
            "Unknown object path",
        );
    }

    let iface = msg.interface.as_str();
    match (iface, msg.member.as_str()) {
        ("", "Inhibit") | (SCREENSAVER_IFACE, "Inhibit") => {
            if msg.signature != "ss" {
                return reply_error(
                    writer,
                    serial_ctr,
                    msg,
                    "org.freedesktop.DBus.Error.InvalidArgs",
                    "Expected signature (ss)",
                );
            }
            let mut cur = Cursor::new(&msg.body, msg.little_endian);
            let app = cur.read_string()?;
            let reason = cur.read_string()?;
            match state.add(&app, &reason, &msg.sender) {
                Ok(cookie) => {
                    lock.sync(state.is_active(), &state.summary_why());
                    reply_u32(writer, serial_ctr, msg, cookie)
                }
                Err(reason_err) => reply_error(
                    writer,
                    serial_ctr,
                    msg,
                    "org.freedesktop.DBus.Error.LimitsExceeded",
                    reason_err,
                ),
            }
        }
        ("", "UnInhibit") | (SCREENSAVER_IFACE, "UnInhibit") => {
            if msg.signature != "u" {
                return reply_error(
                    writer,
                    serial_ctr,
                    msg,
                    "org.freedesktop.DBus.Error.InvalidArgs",
                    "Expected signature (u)",
                );
            }
            let mut cur = Cursor::new(&msg.body, msg.little_endian);
            let cookie = cur.read_u32()?;
            if state.remove(cookie, &msg.sender) {
                lock.sync(state.is_active(), &state.summary_why());
            }
            reply_empty(writer, serial_ctr, msg)
        }
        (INTROSPECTABLE_IFACE, "Introspect") => {
            reply_string(writer, serial_ctr, msg, INTROSPECTION_XML)
        }
        (PEER_IFACE, "Ping") => reply_empty(writer, serial_ctr, msg),
        _ => reply_error(
            writer,
            serial_ctr,
            msg,
            "org.freedesktop.DBus.Error.UnknownMethod",
            "Unknown method",
        ),
    }
}

fn main() -> io::Result<()> {
    unsafe {
        libc::signal(
            libc::SIGTERM,
            handle_signal as *const () as libc::sighandler_t,
        );
        libc::signal(
            libc::SIGINT,
            handle_signal as *const () as libc::sighandler_t,
        );
    }

    let sock_path = session_bus_socket_path()?;
    let mut stream = UnixStream::connect(&sock_path)?;
    authenticate(&mut stream)?;

    let mut writer = stream.try_clone()?;
    let mut reader = BufReader::new(stream);
    let mut serial_ctr = 1u32;

    // 1. Hello
    let hello_reply = send_dbus_call(&mut reader, &mut writer, &mut serial_ctr, "Hello", "", &[])?;
    if hello_reply.msg_type == 3 {
        return Err(io::Error::other(format!("Hello failed: {}", hello_reply.error_name)));
    }

    // 2. Request org.freedesktop.ScreenSaver (DO_NOT_QUEUE = 0x4)
    let mut req_body = Vec::new();
    write_string(&mut req_body, WELL_KNOWN_NAME);
    pad_to(&mut req_body, 4);
    req_body.extend_from_slice(&4u32.to_le_bytes());
    let req_reply = send_dbus_call(
        &mut reader,
        &mut writer,
        &mut serial_ctr,
        "RequestName",
        "su",
        &req_body,
    )?;
    if req_reply.msg_type == 3 {
        return Err(io::Error::other(format!(
            "RequestName failed: {}",
            req_reply.error_name
        )));
    }
    let mut cur = Cursor::new(&req_reply.body, req_reply.little_endian);
    let status = cur.read_u32()?;
    if status != 1 && status != 4 {
        eprintln!("screensaver_inhibit: {WELL_KNOWN_NAME} already owned (status={status}), exiting.");
        return Ok(());
    }

    // 3. Match NameOwnerChanged so vanished/crashed callers release their inhibits
    let mut match_body = Vec::new();
    write_string(
        &mut match_body,
        "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',path='/org/freedesktop/DBus'",
    );
    let _ = send_dbus_call(
        &mut reader,
        &mut writer,
        &mut serial_ctr,
        "AddMatch",
        "s",
        &match_body,
    )?;

    let seed = (unsafe { libc::getpid() } as u32) ^ 0x5a5a_1234;
    let mut state = InhibitState::new(seed);
    let mut lock = InhibitorLock::new();

    while RUNNING.load(Ordering::SeqCst) {
        let msg = match read_message(&mut reader) {
            Ok(m) => m,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => break,
            Err(e) => return Err(e),
        };

        match msg.msg_type {
            1 => {
                handle_method_call(&msg, &mut state, &mut lock, &mut writer, &mut serial_ctr)?;
            }
            4 if msg.interface == DBUS_IFACE
                && msg.member == "NameOwnerChanged"
                && msg.signature == "sss" =>
            {
                let mut c = Cursor::new(&msg.body, msg.little_endian);
                if let (Ok(name), Ok(old_owner), Ok(new_owner)) =
                    (c.read_string(), c.read_string(), c.read_string())
                    && name == old_owner
                    && new_owner.is_empty()
                    && state.remove_owner(&old_owner)
                {
                    lock.sync(state.is_active(), &state.summary_why());
                }
            }
            _ => {}
        }
    }

    lock.release();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inhibit_and_uninhibit_checks_owner_and_non_zero_cookie() {
        let mut st = InhibitState::new(u32::MAX);
        let c1 = st.add("firefox", "Playing video", ":1.10").unwrap();
        assert_eq!(c1, u32::MAX);
        let c2 = st.add("vlc", "Movie", ":1.11").unwrap();
        assert_eq!(c2, 1); // wrapped past 0 cleanly
        assert!(st.is_active());

        // Different sender cannot uninhibit another caller's cookie
        assert!(!st.remove(c1, ":1.11"));
        assert!(st.is_active());

        // Original sender succeeds
        assert!(st.remove(c1, ":1.10"));
        assert!(st.is_active());
        assert!(st.remove(c2, ":1.11"));
        assert!(!st.is_active());
    }

    #[test]
    fn owner_disconnect_clears_all_its_cookies() {
        let mut st = InhibitState::new(10);
        let _ = st.add("chrome", "YouTube", ":1.99").unwrap();
        let _ = st.add("chrome", "Twitch", ":1.99").unwrap();
        assert_eq!(st.inhibitors.len(), 2);
        assert!(st.remove_owner(":1.99"));
        assert!(!st.is_active());
    }

    #[test]
    fn dbus_wire_message_roundtrip_method_call() {
        let mut body = Vec::new();
        write_string(&mut body, "zen-browser");
        write_string(&mut body, "Video Playback");
        let packet = build_message(OutgoingMessage {
            msg_type: 1,
            serial: 42,
            path: Some("/org/freedesktop/ScreenSaver"),
            interface: Some("org.freedesktop.ScreenSaver"),
            member: Some("Inhibit"),
            error_name: None,
            reply_serial: None,
            destination: Some("org.freedesktop.ScreenSaver"),
            signature: Some("ss"),
            body: &body,
        });
        let mut cursor = std::io::Cursor::new(packet);
        let parsed = read_message(&mut cursor).unwrap();
        assert_eq!(parsed.msg_type, 1);
        assert_eq!(parsed.serial, 42);
        assert_eq!(parsed.path, "/org/freedesktop/ScreenSaver");
        assert_eq!(parsed.interface, "org.freedesktop.ScreenSaver");
        assert_eq!(parsed.member, "Inhibit");
        assert_eq!(parsed.signature, "ss");

        let mut bc = Cursor::new(&parsed.body, parsed.little_endian);
        assert_eq!(bc.read_string().unwrap(), "zen-browser");
        assert_eq!(bc.read_string().unwrap(), "Video Playback");
    }
}
