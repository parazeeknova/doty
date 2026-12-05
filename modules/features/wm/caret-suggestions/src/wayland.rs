use std::{
    collections::HashSet,
    io::{self, Write},
    os::fd::{AsFd, AsRawFd},
    time::Instant,
};

use anyhow::{Context, Result, ensure};
use wayland_client::{
    Connection, Dispatch, QueueHandle, WEnum, delegate_noop,
    globals::{GlobalListContents, registry_queue_init},
    protocol::{
        wl_buffer, wl_compositor, wl_keyboard, wl_pointer, wl_region, wl_registry, wl_seat, wl_shm,
        wl_shm_pool, wl_surface,
    },
};
use wayland_protocols::wp::{
    fractional_scale::v1::client::{wp_fractional_scale_manager_v1, wp_fractional_scale_v1},
    presentation_time::client::{wp_presentation, wp_presentation_feedback},
    text_input::zv3::client::zwp_text_input_v3::{ContentHint, ContentPurpose},
    viewporter::client::{wp_viewport, wp_viewporter},
};
use wayland_protocols_misc::{
    zwp_input_method_v2::client::{
        zwp_input_method_keyboard_grab_v2 as grab, zwp_input_method_manager_v2 as ime_manager,
        zwp_input_method_v2 as ime, zwp_input_popup_surface_v2 as popup,
    },
    zwp_virtual_keyboard_v1::client::{
        zwp_virtual_keyboard_manager_v1 as vk_manager, zwp_virtual_keyboard_v1 as vk,
    },
};

use crate::{
    Options,
    keyboard::{Action, Keyboard},
    personal::Storage,
    predictor::{
        Candidate, PersonalWords, Predictor, Request, Surrounding, learnable, typed_boundary,
    },
    renderer::{HEIGHT, Pixels, Renderer, View, WIDTH},
};

type Slots = [Option<Candidate>; 3];

#[derive(Default)]
struct Pending {
    active: Option<bool>,
    allowed: Option<bool>,
    surrounding: Option<Surrounding>,
}

#[derive(Clone)]
struct Offer {
    view: View,
    text_revision: u64,
    slots: Slots,
}

struct State {
    predictor: Predictor,
    personal: PersonalWords,
    storage: Option<Storage>,
    renderer: Renderer,
    compositor: wl_compositor::WlCompositor,
    shm: wl_shm::WlShm,
    surface: wl_surface::WlSurface,
    viewport: Option<wp_viewport::WpViewport>,
    fractional_scale: Option<wp_fractional_scale_v1::WpFractionalScaleV1>,
    presentation: Option<wp_presentation::WpPresentation>,
    method: ime::ZwpInputMethodV2,
    keyboard_grab: Option<grab::ZwpInputMethodKeyboardGrabV2>,
    virtual_keyboard: vk::ZwpVirtualKeyboardV1,
    keymap_ready: bool,
    keyboard: Option<Keyboard>,
    forwarded: HashSet<u32>,
    consumed: HashSet<u32>,
    pending: Pending,
    surrounding: Option<Surrounding>,
    expect_edit: Option<(Surrounding, String, String)>,
    active: bool,
    allowed: bool,
    caret_valid: bool,
    unavailable: bool,
    serial: u32,
    awaiting_text: bool,
    text_revision: u64,
    offer_revision: u64,
    scale: i32,
    selected: Option<usize>,
    slots: Slots,
    requested: Option<Offer>,
    displayed: Option<Offer>,
    mapped_pixels: bool,
    tab_center: bool,
    pass_through: bool,
    dirty: bool,
    trace: bool,
    prediction_start: Instant,
    pointer_slot: Option<usize>,
    pointer_pressed: Option<(u64, usize)>,
    neural: Option<crate::neural::Worker>,
}

impl State {
    fn paint(
        &self,
        pixels: &[u8],
        width: i32,
        height: i32,
        scale: i32,
        clickable: bool,
        qh: &QueueHandle<Self>,
    ) -> Result<()> {
        let mut file = tempfile::tempfile()?;
        file.write_all(pixels)?;
        let pool = self
            .shm
            .create_pool(file.as_fd(), pixels.len().try_into()?, qh, ());
        let buffer = pool.create_buffer(
            0,
            width,
            height,
            width * 4,
            wl_shm::Format::Argb8888,
            qh,
            (),
        );
        pool.destroy();
        let region = self.compositor.create_region(qh, ());
        if clickable {
            region.add(0, 0, width / scale, height / scale);
        }
        self.surface.set_input_region(Some(&region));
        region.destroy();
        if let Some(viewport) = &self.viewport {
            self.surface.set_buffer_scale(1);
            viewport.set_destination(width / scale, height / scale);
        } else {
            self.surface.set_buffer_scale(scale);
        }
        self.surface.attach(Some(&buffer), 0, 0);
        self.surface.damage_buffer(0, 0, width, height);
        self.surface.commit();
        Ok(())
    }

    fn update_renderer(&mut self, qh: &QueueHandle<Self>) -> Result<()> {
        if !self.dirty {
            return Ok(());
        }
        self.dirty = false;
        self.offer_revision += 1;
        let visible = self.active
            && self.allowed
            && self.caret_valid
            && self.slots.iter().any(Option::is_some);
        if visible {
            let view = View {
                revision: self.offer_revision,
                slots: self
                    .slots
                    .clone()
                    .map(|entry| entry.map(|candidate| candidate.label)),
                selected: self.selected,
                scale: self.scale,
                width: WIDTH,
                height: HEIGHT,
            };
            self.requested = Some(Offer {
                view: view.clone(),
                text_revision: self.text_revision,
                slots: self.slots.clone(),
            });
            self.renderer.send(view);
        } else {
            self.requested = None;
            self.displayed = None;
            self.pointer_pressed = None;
            if self.mapped_pixels {
                self.paint(&[0; 4], 1, 1, 1, false, qh)?;
                self.mapped_pixels = false;
            }
        }
        Ok(())
    }

    fn show_frame(&mut self, frame: Pixels, qh: &QueueHandle<Self>) -> Result<()> {
        if let Some(offer) = &self.requested
            && offer.view.revision == frame.revision
            && offer.text_revision == self.text_revision
            && frame.width == WIDTH * offer.view.scale
            && frame.height == HEIGHT * offer.view.scale
            && self.caret_valid
            && self.active
            && self.allowed
        {
            if self.trace
                && let Some(presentation) = &self.presentation
            {
                presentation.feedback(&self.surface, qh, (frame.revision, self.prediction_start));
            }
            self.paint(
                &frame.bytes,
                frame.width,
                frame.height,
                offer.view.scale,
                true,
                qh,
            )?;
            self.displayed = Some(offer.clone());
            self.mapped_pixels = true;
            if self.trace {
                eprintln!(
                    "caret frame {} in {} µs",
                    frame.revision,
                    self.prediction_start.elapsed().as_micros()
                );
            }
        }
        Ok(())
    }

    fn invalidate(&mut self) {
        self.text_revision += 1;
        self.displayed = None;
        self.selected = None;
        self.slots = Default::default();
        self.dirty = true;
    }

    fn learn(&mut self, previous: &str, word: &str) {
        if let Some(storage) = &self.storage
            && learnable(word)
            && (previous.is_empty() || learnable(previous))
        {
            self.personal.add(previous, word, 1);
            storage.record(previous, word);
        }
    }

    fn done(&mut self, qh: &QueueHandle<Self>) {
        self.serial = self.serial.wrapping_add(1);
        let state = std::mem::take(&mut self.pending);
        let old_active = self.active;
        let old_allowed = self.allowed;
        if let Some(active) = state.active {
            self.active = active;
            self.allowed = false;
            self.expect_edit = None;
            self.surrounding = None;
            self.awaiting_text = false;
        }
        if let Some(allowed) = state.allowed {
            self.allowed = allowed;
        }
        self.allowed &= self.active;

        if self.allowed && !self.pass_through && self.keyboard_grab.is_none() {
            self.keyboard_grab = Some(self.method.grab_keyboard(qh, ()));
        }
        self.release_inactive_grab();
        if !self.allowed {
            self.surrounding = None;
            self.expect_edit = None;
            self.invalidate();
            if let Some(worker) = &self.neural {
                worker.clear();
            }
            return;
        }
        let Some(new) = state.surrounding else {
            // Hyprland sends geometry-only updates as well, so a done with no
            // replacement snapshot can keep the last known text in this context.
            return;
        };
        self.awaiting_text = false;
        if old_active == self.active
            && old_allowed == self.allowed
            && self.surrounding.as_ref() == Some(&new)
        {
            return;
        }

        if let Some((expected, previous, word)) = self.expect_edit.take() {
            if new.confirms(&expected) {
                self.learn(&previous, &word);
            }
        } else if let Some((previous, word)) = self
            .surrounding
            .as_ref()
            .and_then(|old| typed_boundary(old, &new))
        {
            self.learn(&previous, &word);
        }

        self.invalidate();
        self.prediction_start = Instant::now();
        if let Some(request) = Request::new(&new) {
            self.slots = self.predictor.predict(&request, &self.personal);
            if let Some(worker) = &self.neural {
                worker.suggest(self.text_revision, &request, &self.slots);
            }
        }
        if self.trace {
            eprintln!(
                "caret snapshot {} indexed in {} µs",
                self.text_revision,
                self.prediction_start.elapsed().as_micros()
            );
        }
        self.surrounding = Some(new);
    }

    fn release_inactive_grab(&mut self) {
        if !self.allowed && self.forwarded.is_empty() && self.consumed.is_empty() {
            if let Some(grab) = self.keyboard_grab.take() {
                grab.release();
            }
            self.keymap_ready = false;
            self.keyboard = None;
        }
    }

    fn accept(&mut self, slot: usize) -> bool {
        let Some(offer) = &self.displayed else {
            return false;
        };
        if !self.active
            || self.awaiting_text
            || !self.allowed
            || !self.caret_valid
            || offer.text_revision != self.text_revision
        {
            return false;
        }
        let Some((snapshot, chosen)) = self.surrounding.as_ref().zip(offer.slots[slot].as_ref())
        else {
            return false;
        };
        let Some(expected) = snapshot.edited(chosen) else {
            return false;
        };
        if let Some(request) = Request::new(snapshot) {
            let previous = if request.prefix.is_empty() && chosen.range.start != snapshot.cursor {
                String::new()
            } else {
                request.previous
            };
            self.expect_edit = Some((expected, previous, chosen.label.clone()));
        }
        let before = snapshot.cursor - chosen.range.start;
        let after = chosen.range.end - snapshot.cursor;
        if before != 0 || after != 0 {
            self.method
                .delete_surrounding_text(before as u32, after as u32);
        }
        self.method.commit_string(chosen.replacement.clone());
        self.method.commit(self.serial);
        self.invalidate();
        if self.trace {
            eprintln!("caret accepted slot {}", slot + 1);
        }
        true
    }

    fn handle_action(&mut self, action: Action) -> bool {
        let Some(offer) = &self.displayed else {
            return false;
        };
        if !self.allowed
            || self.awaiting_text
            || offer.text_revision != self.text_revision
            || !self.caret_valid
        {
            return false;
        }
        match action {
            Action::Accept(slot) => self.accept(slot),
            Action::Tab => self
                .selected
                .or(self.tab_center.then_some(1))
                .is_some_and(|slot| self.accept(slot)),
            Action::Arm => {
                self.slots = offer.slots.clone();
                self.selected = [1, 0, 2]
                    .into_iter()
                    .find(|&index| offer.slots[index].is_some());
                self.dirty = true;
                self.selected.is_some()
            }
            Action::Move(delta) => {
                let Some(selected) = self.selected else {
                    return false;
                };
                let slots =
                    std::iter::successors(Some(selected as isize + delta), |i| Some(i + delta));
                if let Some(target) = slots
                    .take_while(|i| (0..3).contains(i))
                    .find(|&i| offer.slots[i as usize].is_some())
                {
                    self.selected = Some(target as usize);
                    self.dirty = true;
                }
                true
            }
            Action::Escape => {
                let used = self.selected.take().is_some();
                self.dirty |= used;
                used
            }
        }
    }

    fn apply_neural(&mut self) {
        let Some(worker) = &mut self.neural else {
            return;
        };
        let Some(result) = worker.result() else {
            return;
        };
        if !self.allowed
            || result.revision != self.text_revision
            || self.selected.is_some()
            || self.pointer_pressed.is_some()
        {
            return;
        }
        if let Some(snapshot) = &self.surrounding
            && let Some(request) = Request::new(snapshot)
        {
            let mut slots = self.slots.clone();
            let mut suggestions = result.words.into_iter().filter(|word| {
                slots[1]
                    .as_ref()
                    .is_none_or(|fix| !fix.label.eq_ignore_ascii_case(word))
            });
            let first = suggestions.next();
            let second = suggestions.next();
            if let Some(first) = first {
                slots[0] = Some(request.candidate(&first));
                if let Some(second) = second {
                    slots[2] = Some(request.candidate(&second));
                } else if slots[2] == slots[0] {
                    slots[2] = None;
                }
                if slots != self.slots {
                    if self.trace {
                        eprintln!("caret neural refinement {}", self.text_revision);
                    }
                    self.slots = slots;
                    self.dirty = true;
                }
            }
        }
    }
}

pub fn run(options: Options) -> Result<()> {
    let connection = Connection::connect_to_env().context("Connecting to the Wayland session")?;
    let (globals, mut queue) = registry_queue_init::<State>(&connection)?;
    let qh = queue.handle();
    let seat: wl_seat::WlSeat = globals.bind(&qh, 5..=8, ())?;
    let compositor: wl_compositor::WlCompositor = globals.bind(&qh, 4..=6, ())?;
    let shm: wl_shm::WlShm = globals.bind(&qh, 1..=1, ())?;
    let im_manager: ime_manager::ZwpInputMethodManagerV2 = globals.bind(&qh, 1..=1, ())?;
    let vk_manager: vk_manager::ZwpVirtualKeyboardManagerV1 = globals.bind(&qh, 1..=1, ())?;
    let method = im_manager.get_input_method(&seat, &qh, ());
    let virtual_keyboard = vk_manager.create_virtual_keyboard(&seat, &qh, ());
    let surface = compositor.create_surface(&qh, ());
    let _popup = method.get_input_popup_surface(&surface, &qh, ());
    let viewporter: Option<wp_viewporter::WpViewporter> = globals.bind(&qh, 1..=1, ()).ok();
    let scale_manager: Option<wp_fractional_scale_manager_v1::WpFractionalScaleManagerV1> =
        globals.bind(&qh, 1..=1, ()).ok();
    let viewport = viewporter
        .as_ref()
        .map(|manager| manager.get_viewport(&surface, &qh, ()));
    let fractional_scale = viewport
        .as_ref()
        .and(scale_manager.as_ref())
        .map(|manager| manager.get_fractional_scale(&surface, &qh, ()));
    let presentation: Option<wp_presentation::WpPresentation> = options
        .trace
        .then(|| globals.bind(&qh, 1..=2, ()).ok())
        .flatten();
    let renderer = Renderer::start(&options.qml, options.imports.as_deref())?;
    let (storage, personal) = match options.personal.as_deref() {
        Some(path) => {
            let (storage, words) = Storage::start(path)?;
            (Some(storage), words)
        }
        None => (None, PersonalWords::default()),
    };
    let neural = options
        .model
        .map(crate::neural::Worker::start)
        .transpose()?;
    let mut state = State {
        predictor: Predictor::new(),
        personal,
        storage,
        renderer,
        compositor,
        shm,
        surface,
        viewport,
        fractional_scale,
        presentation,
        method,
        keyboard_grab: None,
        virtual_keyboard,
        keyboard: None,
        keymap_ready: false,
        forwarded: HashSet::new(),
        consumed: HashSet::new(),
        pending: Pending::default(),
        surrounding: None,
        expect_edit: None,
        active: false,
        allowed: false,
        caret_valid: false,
        unavailable: false,
        serial: 0,
        awaiting_text: false,
        text_revision: 0,
        offer_revision: 0,
        scale: 1,
        selected: None,
        slots: Default::default(),
        requested: None,
        displayed: None,
        mapped_pixels: false,
        tab_center: options.tab_center,
        pass_through: options.pass_through,
        dirty: true,
        trace: options.trace,
        prediction_start: Instant::now(),
        pointer_slot: None,
        pointer_pressed: None,
        neural,
    };
    queue.roundtrip(&mut state)?;
    ensure!(
        !state.unavailable,
        "Another input method already owns this Wayland seat"
    );
    state.paint(&[0; 4], 1, 1, 1, false, &qh)?;
    loop {
        queue.dispatch_pending(&mut state)?;
        ensure!(
            !state.unavailable,
            "The compositor released the input method"
        );
        state.apply_neural();
        state.update_renderer(&qh)?;
        for frame in state.renderer.step()? {
            state.show_frame(frame, &qh)?;
        }
        let writable = match connection.flush() {
            Ok(()) => false,
            Err(wayland_client::backend::WaylandError::Io(error))
                if error.kind() == io::ErrorKind::WouldBlock =>
            {
                true
            }
            Err(error) => return Err(error.into()),
        };
        let Some(read) = queue.prepare_read() else {
            continue;
        };
        let [listener, stream] = state.renderer.poll_fds();
        let mut fds = [
            libc::pollfd {
                fd: read.connection_fd().as_raw_fd(),
                events: libc::POLLIN | if writable { libc::POLLOUT } else { 0 },
                revents: 0,
            },
            listener,
            stream,
            libc::pollfd {
                fd: state.neural.as_ref().map_or(-1, |worker| worker.poll_fd()),
                events: libc::POLLIN,
                revents: 0,
            },
        ];
        let ready = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, 1000) };
        if ready < 0 {
            let error = io::Error::last_os_error();
            if error.kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Err(error.into());
        }
        if fds[0].revents & (libc::POLLIN | libc::POLLERR | libc::POLLHUP) != 0 {
            match read.read() {
                Ok(_) => {}
                Err(wayland_client::backend::WaylandError::Io(error))
                    if error.kind() == io::ErrorKind::WouldBlock => {}
                Err(error) => return Err(error.into()),
            }
        }
    }
}

impl Dispatch<ime::ZwpInputMethodV2, ()> for State {
    fn event(
        state: &mut Self,
        _: &ime::ZwpInputMethodV2,
        event: ime::Event,
        _: &(),
        _: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        match event {
            ime::Event::Activate => {
                state.pending = Pending {
                    active: Some(true),
                    ..Default::default()
                };
                state.caret_valid = false;
                state.invalidate();
            }
            ime::Event::Deactivate => {
                if let Some(worker) = &state.neural {
                    worker.clear();
                }
                state.pending = Pending {
                    active: Some(false),
                    ..Default::default()
                };
                state.caret_valid = false;
                state.invalidate();
            }
            ime::Event::SurroundingText {
                text,
                cursor,
                anchor,
            } => {
                state.pending.surrounding = Some(Surrounding {
                    text,
                    cursor: cursor as usize,
                    anchor: anchor as usize,
                });
            }
            ime::Event::ContentType { hint, purpose } => {
                let allowed = matches!(hint, WEnum::Value(hint) if !hint.intersects(ContentHint::HiddenText | ContentHint::SensitiveData))
                    && matches!(
                        purpose,
                        WEnum::Value(ContentPurpose::Normal | ContentPurpose::Alpha)
                    );
                state.pending.allowed = Some(allowed);
            }
            ime::Event::Done => state.done(qh),
            ime::Event::Unavailable => state.unavailable = true,
            _ => {}
        }
    }
}

impl Dispatch<grab::ZwpInputMethodKeyboardGrabV2, ()> for State {
    fn event(
        state: &mut Self,
        _: &grab::ZwpInputMethodKeyboardGrabV2,
        event: grab::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        match event {
            grab::Event::Keymap {
                format: WEnum::Value(wl_keyboard::KeymapFormat::XkbV1),
                fd,
                size,
            } => {
                state.virtual_keyboard.keymap(
                    wl_keyboard::KeymapFormat::XkbV1 as u32,
                    fd.as_fd(),
                    size,
                );
                state.keymap_ready = true;
                state.keyboard = Keyboard::from_keymap(fd.as_fd(), size)
                    .map_err(|error| eprintln!("caret xkb: {error}"))
                    .ok();
            }
            grab::Event::Modifiers {
                mods_depressed,
                mods_latched,
                mods_locked,
                group,
                ..
            } => {
                if let Some(keyboard) = &state.keyboard {
                    keyboard.modifiers(mods_depressed, mods_latched, mods_locked, group);
                }
                if state.keymap_ready {
                    state.virtual_keyboard.modifiers(
                        mods_depressed,
                        mods_latched,
                        mods_locked,
                        group,
                    );
                }
            }
            grab::Event::Key {
                time,
                key,
                state: WEnum::Value(key_state),
                ..
            } if state.keymap_ready => {
                let pressed = key_state == wl_keyboard::KeyState::Pressed;
                if pressed {
                    if state.consumed.contains(&key) {
                        return;
                    }
                    let action = state
                        .keyboard
                        .as_ref()
                        .and_then(|keyboard| keyboard.action(key));
                    if action.is_some_and(|action| state.handle_action(action)) {
                        state.consumed.insert(key);
                        return;
                    }
                    if state.selected.take().is_some() {
                        state.dirty = true;
                    }
                    if state.forwarded.insert(key) {
                        if state.allowed
                            && !state
                                .keyboard
                                .as_ref()
                                .is_some_and(|keyboard| keyboard.is_modifier(key))
                        {
                            state.awaiting_text = true;
                        }
                        state.virtual_keyboard.key(time, key, key_state as u32);
                    }
                } else if !state.consumed.remove(&key) && state.forwarded.remove(&key) {
                    state.virtual_keyboard.key(time, key, key_state as u32);
                }
                state.release_inactive_grab();
            }
            _ => {}
        }
    }
}

impl Dispatch<popup::ZwpInputPopupSurfaceV2, ()> for State {
    fn event(
        state: &mut Self,
        _: &popup::ZwpInputPopupSurfaceV2,
        event: popup::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let popup::Event::TextInputRectangle { height, .. } = event {
            // The compositor sends height zero for a field without an anchor.
            let valid = (1..=160).contains(&height);
            if state.caret_valid != valid {
                state.caret_valid = valid;
                state.dirty = true;
            }
        }
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for State {
    fn event(
        _: &mut Self,
        seat: &wl_seat::WlSeat,
        event: wl_seat::Event,
        _: &(),
        _: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        if let wl_seat::Event::Capabilities {
            capabilities: WEnum::Value(caps),
        } = event
            && caps.contains(wl_seat::Capability::Pointer)
        {
            seat.get_pointer(qh, ());
        }
    }
}

impl Dispatch<wl_pointer::WlPointer, ()> for State {
    fn event(
        state: &mut Self,
        _: &wl_pointer::WlPointer,
        event: wl_pointer::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        let slot_at = |x: f64, y: f64| {
            ((0.0..f64::from(WIDTH)).contains(&x) && (0.0..f64::from(HEIGHT)).contains(&y))
                .then_some((x / (f64::from(WIDTH) / 3.0)) as usize)
        };
        match event {
            wl_pointer::Event::Enter {
                surface,
                surface_x,
                surface_y,
                ..
            } if surface == state.surface => {
                state.pointer_slot = slot_at(surface_x, surface_y);
            }
            wl_pointer::Event::Motion {
                surface_x,
                surface_y,
                ..
            } => {
                state.pointer_slot = slot_at(surface_x, surface_y);
            }
            wl_pointer::Event::Leave { .. } => {
                state.pointer_slot = None;
                state.pointer_pressed = None;
            }
            wl_pointer::Event::Button {
                button: 0x110,
                state: WEnum::Value(button),
                ..
            } => {
                let hover = state
                    .displayed
                    .as_ref()
                    .zip(state.pointer_slot)
                    .map(|(offer, slot)| (offer.view.revision, slot));
                if button == wl_pointer::ButtonState::Pressed {
                    state.pointer_pressed = hover;
                } else if let Some((_, slot)) = state
                    .pointer_pressed
                    .take()
                    .filter(|pressed| Some(*pressed) == hover)
                {
                    state.accept(slot);
                }
            }
            _ => {}
        }
    }
}

impl Dispatch<wl_surface::WlSurface, ()> for State {
    fn event(
        state: &mut Self,
        _: &wl_surface::WlSurface,
        event: wl_surface::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let wl_surface::Event::PreferredBufferScale { factor } = event
            && state.fractional_scale.is_none()
        {
            state.scale = factor.clamp(1, 4);
            state.dirty = true;
        }
    }
}

impl Dispatch<wl_buffer::WlBuffer, ()> for State {
    fn event(
        _: &mut Self,
        buffer: &wl_buffer::WlBuffer,
        event: wl_buffer::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let wl_buffer::Event::Release = event {
            buffer.destroy();
        }
    }
}

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(
        _: &mut Self,
        _: &wl_registry::WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

delegate_noop!(State: ignore wl_compositor::WlCompositor);
delegate_noop!(State: ignore wl_region::WlRegion);
delegate_noop!(State: ignore wl_shm::WlShm);
delegate_noop!(State: ignore wl_shm_pool::WlShmPool);
delegate_noop!(State: ignore ime_manager::ZwpInputMethodManagerV2);
delegate_noop!(State: ignore vk_manager::ZwpVirtualKeyboardManagerV1);
delegate_noop!(State: ignore vk::ZwpVirtualKeyboardV1);

impl Dispatch<wp_fractional_scale_v1::WpFractionalScaleV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &wp_fractional_scale_v1::WpFractionalScaleV1,
        event: wp_fractional_scale_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let wp_fractional_scale_v1::Event::PreferredScale { scale } = event {
            let raster_scale = (scale.div_ceil(120) as i32).clamp(1, 4);
            if state.scale != raster_scale {
                state.scale = raster_scale;
                state.dirty = true;
            }
        }
    }
}

impl Dispatch<wp_presentation_feedback::WpPresentationFeedback, (u64, Instant)> for State {
    fn event(
        _: &mut Self,
        _: &wp_presentation_feedback::WpPresentationFeedback,
        event: wp_presentation_feedback::Event,
        &(revision, start): &(u64, Instant),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let wp_presentation_feedback::Event::Presented { .. } = event {
            eprintln!(
                "caret presented frame {revision} within {} µs",
                start.elapsed().as_micros()
            );
        }
    }
}

delegate_noop!(State: ignore wp_presentation::WpPresentation);
delegate_noop!(State: ignore wp_viewporter::WpViewporter);
delegate_noop!(State: ignore wp_viewport::WpViewport);
delegate_noop!(State: ignore wp_fractional_scale_manager_v1::WpFractionalScaleManagerV1);
