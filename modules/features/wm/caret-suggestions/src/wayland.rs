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
use wayland_protocols::ext::data_control::v1::client::{
    ext_data_control_device_v1 as data_device, ext_data_control_manager_v1 as data_manager,
    ext_data_control_offer_v1 as data_offer,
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
    clipboard::{Clipboard, OfferTypes},
    extras::{self, Field, email_address},
    feedback::{self, Feedback},
    keyboard::{Action, Keyboard},
    personal::{Storage, learnable_entry},
    predictor::{
        PersonalWords, Predictor, Request, SLOT_PRIORITY, Slots, Surrounding, context_before_word,
        learnable, phrase_context, ranked_slots_with_limit, typed_boundary,
    },
    renderer::{HEIGHT, Layout, Pixels, Renderer, View},
    tone::Tone,
};

#[derive(Default)]
struct Pending {
    active: Option<bool>,
    field: Option<Field>,
    surrounding: Option<Surrounding>,
}

#[derive(Clone)]
struct Offer {
    view: View,
    text_revision: u64,
    slots: Slots,
}

struct ExpectedEdit {
    text: Surrounding,
    previous: String,
    word: String,
    correction_source: Option<String>,
    tone: Tone,
}

#[derive(Default)]
struct GrabForwarding {
    keymap_ready: bool,
    vk_keymap_ready: bool,
    keymap_bytes: Vec<u8>,
    mods_depressed: u32,
    forwarded: HashSet<u32>,
    consumed: HashSet<u32>,
}

impl GrabForwarding {
    fn on_keymap(&mut self, raw: Vec<u8>) -> bool {
        let changed = !self.vk_keymap_ready || self.keymap_bytes != raw;
        if changed {
            self.keymap_bytes = raw;
        }
        self.vk_keymap_ready = true;
        self.keymap_ready = true;
        changed
    }

    fn on_keymap_fallback(&mut self) -> bool {
        let send = !self.vk_keymap_ready;
        self.vk_keymap_ready = true;
        self.keymap_ready = true;
        send
    }

    fn on_modifiers(&mut self, depressed: u32) -> bool {
        self.mods_depressed = depressed;
        self.vk_keymap_ready
    }

    fn can_handle_press(&self) -> bool {
        self.vk_keymap_ready && self.keymap_ready
    }

    fn is_consumed(&self, key: u32) -> bool {
        self.consumed.contains(&key)
    }

    fn mark_consumed(&mut self, key: u32) {
        self.consumed.insert(key);
    }

    fn mark_forwarded(&mut self, key: u32) -> bool {
        self.forwarded.insert(key)
    }

    fn on_key_release(&mut self, key: u32) -> bool {
        if !self.vk_keymap_ready || self.consumed.remove(&key) {
            return false;
        }
        // Forward releases even for keys pressed before the grab started
        // (for example Ctrl+T opening a focused URL bar or Ctrl+` opening a terminal).
        self.forwarded.remove(&key);
        true
    }

    fn should_release_grab(&self, allowed: bool) -> bool {
        !allowed
            && self.forwarded.is_empty()
            && self.consumed.is_empty()
            && self.mods_depressed == 0
    }

    fn on_grab_released(&mut self) {
        self.keymap_ready = false;
        self.mods_depressed = 0;
    }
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
    grab_state: GrabForwarding,
    keyboard: Option<Keyboard>,
    pending: Pending,
    surrounding: Option<Surrounding>,
    expect_edit: Option<ExpectedEdit>,
    field: Field,
    clipboard: Clipboard,
    private: bool,
    email_touched: bool,
    active: bool,
    allowed: bool,
    caret_valid: bool,
    unavailable: bool,
    serial: u32,
    awaiting_text: bool,
    word_key_pending: bool,
    feedback: Feedback,
    text_revision: u64,
    offer_revision: u64,
    scale: i32,
    selected: Option<usize>,
    slots: Slots,
    requested: Option<Offer>,
    displayed: Option<(Offer, Layout)>,
    mapped_pixels: bool,
    tab_center: bool,
    pass_through: bool,
    dirty: bool,
    trace: bool,
    prediction_start: Instant,
    pointer_position: Option<(f64, f64)>,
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
            && frame.scale == offer.view.scale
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
            self.displayed = Some((offer.clone(), frame.layout));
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
        self.learn_weighted(previous, word, 1);
    }

    fn learn_weighted(&mut self, previous: &str, word: &str, count: u32) {
        if let Some(storage) = &self.storage
            && !self.private
            && !self.personal.ignored(word)
            && learnable_entry(previous, word)
        {
            self.personal.add(previous, word, count);
            storage.record_weighted(previous, word, count);
        }
    }

    fn end_email_field(&mut self) {
        if self.field == Field::Email
            && self.email_touched
            && let Some(value) = self
                .surrounding
                .as_ref()
                .map(|snapshot| snapshot.text.trim().to_owned())
        {
            self.learn("@email", &value);
        }
        self.email_touched = false;
    }

    fn predict(&mut self, snapshot: &Surrounding, request_neural: bool) {
        let guest = PersonalWords::default();
        let personal = if self.private { &guest } else { &self.personal };
        if let Some(slots) =
            extras::predict(snapshot, self.field, personal, &self.clipboard.context)
        {
            self.slots = slots;
        } else if let Some(request) = Request::new(snapshot) {
            self.slots =
                self.predictor
                    .predict_with_clipboard(&request, personal, &self.clipboard.context);
            if request_neural
                && !self.private
                && !self.predictor.prefers_hinglish(&request)
                && self
                    .clipboard
                    .context
                    .next_words(&request.previous, request.prefix)
                    .next()
                    .is_none()
                && let Some(worker) = &self.neural
            {
                worker.suggest(self.text_revision, &request, &self.slots);
            }
        }
    }

    fn refresh_current(&mut self) {
        if !self.allowed {
            return;
        }
        self.invalidate();
        if self.awaiting_text {
            return;
        }
        self.prediction_start = Instant::now();
        if let Some(snapshot) = self.surrounding.take() {
            self.predict(&snapshot, false);
            self.surrounding = Some(snapshot);
        }
    }

    fn done(&mut self, qh: &QueueHandle<Self>) {
        self.serial = self.serial.wrapping_add(1);
        let state = std::mem::take(&mut self.pending);
        let old_active = self.active;
        let old_allowed = self.allowed;
        let old_field = self.field;
        if let Some(active) = state.active {
            self.end_email_field();
            self.active = active;
            self.allowed = false;
            self.field = Field::Protected;
            self.clipboard.clear();
            self.expect_edit = None;
            self.surrounding = None;
            self.awaiting_text = false;
            self.word_key_pending = false;
            self.feedback = Feedback::default();
        }
        if let Some(field) = state.field {
            self.field = field;
        }
        self.allowed = self.active && self.field != Field::Protected;

        if self.allowed && !self.pass_through && self.keyboard_grab.is_none() {
            self.keyboard_grab = Some(self.method.grab_keyboard(qh, ()));
        }
        self.release_inactive_grab();
        if !self.allowed {
            self.word_key_pending = false;
            self.feedback = Feedback::default();
            self.email_touched = false;
            self.clipboard.clear();
            self.surrounding = None;
            self.expect_edit = None;
            self.invalidate();
            if let Some(worker) = &self.neural {
                worker.clear();
            }
            return;
        }
        if !self.private {
            self.clipboard.start();
        }
        let Some(new) = state.surrounding else {
            // Hyprland sends geometry-only updates as well, so a done with no
            // replacement snapshot can keep the last known text in this context.
            return;
        };
        let typed = std::mem::take(&mut self.awaiting_text);
        self.email_touched |= self.field == Field::Email
            && typed
            && self
                .surrounding
                .as_ref()
                .is_some_and(|old| old.text != new.text);
        if old_active == self.active
            && old_allowed == self.allowed
            && old_field == self.field
            && self.surrounding.as_ref() == Some(&new)
        {
            return;
        }

        let literal_key = std::mem::take(&mut self.word_key_pending);
        let completion_prefix = if self.field == Field::Text
            && old_field == Field::Text
            && !self.private
            && self.storage.is_some()
            && let Some(old) = &self.surrounding
        {
            let offered = self
                .displayed
                .as_ref()
                .and_then(|(offer, _)| offer.slots[1].as_ref());
            self.feedback.advance(old, &new, offered, literal_key)
        } else {
            self.feedback = Feedback::default();
            None
        };
        if let Some(edit) = self.expect_edit.take() {
            if new.confirms(&edit.text) {
                self.learn(&edit.previous, &edit.word);
                if let Some(key) = edit.tone.key(&edit.previous) {
                    self.learn_weighted(&key, &edit.word, 2);
                }
                if let Some(source) = edit.correction_source {
                    self.learn(&format!("@fix:{source}"), &edit.word);
                }
            }
        } else if self.field == Field::Text
            && old_field == Field::Text
            && let Some((previous, word)) = self
                .surrounding
                .as_ref()
                .and_then(|old| typed_boundary(old, &new))
        {
            let tone = self
                .surrounding
                .as_ref()
                .and_then(context_before_word)
                .map_or(Tone::Neutral, |context| self.predictor.tone(context));
            self.learn(&previous, &word);
            if let Some(prefix) = completion_prefix {
                self.learn(&feedback::key(tone, &previous, &prefix), &word);
            }
            if let Some(key) = tone.key(&previous) {
                self.learn(&key, &word);
            }
            if learnable(&word)
                && let Some(context) = self.surrounding.as_ref().and_then(phrase_context)
            {
                self.learn(&format!("@phrase:{context}"), &word);
            }
        }

        self.invalidate();
        self.prediction_start = Instant::now();
        self.predict(&new, true);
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
        if self.grab_state.should_release_grab(self.allowed) {
            if let Some(grab) = self.keyboard_grab.take() {
                grab.release();
            }
            self.grab_state.on_grab_released();
            self.keyboard = None;
        }
    }

    fn accept(&mut self, slot: usize) -> bool {
        let Some((offer, _)) = &self.displayed else {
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
        let word = chosen.replacement.trim();
        let request = Request::new(snapshot);
        let tone = request.as_ref().map_or(Tone::Neutral, |request| {
            self.predictor.tone(request.context)
        });
        let previous = if email_address(word) {
            "@email".to_owned()
        } else {
            request
                .filter(|request| {
                    !request.prefix.is_empty() || chosen.range.start == snapshot.cursor
                })
                .map_or_else(String::new, |request| request.previous)
        };
        let correction_source = chosen
            .correction
            .then(|| {
                snapshot.text[chosen.range.clone()]
                    .trim()
                    .to_ascii_lowercase()
            })
            .filter(|source| learnable(source));
        self.expect_edit = Some(ExpectedEdit {
            text: expected,
            previous,
            word: word.to_owned(),
            correction_source,
            tone,
        });
        let before = snapshot.cursor - chosen.range.start;
        let after = chosen.range.end - snapshot.cursor;
        if before != 0 || after != 0 {
            self.method
                .delete_surrounding_text(before as u32, after as u32);
        }
        self.method.commit_string(chosen.replacement.clone());
        self.method.commit(self.serial);
        self.feedback = Feedback::default();
        self.word_key_pending = false;
        self.invalidate();
        if self.trace {
            eprintln!("caret accepted slot {}", slot + 1);
        }
        true
    }

    fn handle_action(&mut self, action: Action) -> bool {
        if matches!(action, Action::Escape | Action::Forget) {
            self.feedback.dismiss();
        }
        if matches!(action, Action::Privacy) && self.allowed {
            self.private = !self.private;
            self.expect_edit = None;
            self.email_touched = false;
            self.feedback = Feedback::default();
            self.word_key_pending = false;
            self.clipboard.clear();
            if !self.private {
                self.clipboard.start();
            }
            if let Some(worker) = &self.neural {
                worker.clear();
            }
            self.refresh_current();
            return true;
        }
        let Some((offer, _)) = &self.displayed else {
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
            Action::Forget => {
                if self.private {
                    return false;
                }
                let Some(word) = offer.slots[self.selected.unwrap_or(1)]
                    .as_ref()
                    .map(|candidate| candidate.replacement.trim().to_owned())
                    .filter(|word| learnable(word) || email_address(word))
                else {
                    return false;
                };
                self.personal.add("@ignore", &word, 1);
                if let Some(storage) = &self.storage {
                    storage.record("@ignore", &word);
                }
                self.refresh_current();
                true
            }
            Action::Privacy => false,
            Action::Tab => self
                .selected
                .or((self.tab_center && self.field == Field::Text).then_some(1))
                .is_some_and(|slot| self.accept(slot)),
            Action::Arm => {
                self.slots = offer.slots.clone();
                self.selected = SLOT_PRIORITY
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
            || self.private
            || self.field != Field::Text
            || result.revision != self.text_revision
            || self.selected.is_some()
            || self.pointer_pressed.is_some()
        {
            return;
        }
        if let Some(snapshot) = &self.surrounding
            && let Some(request) = Request::new(snapshot)
        {
            let tone = self.predictor.tone(request.context);
            let priority = self.slots[1].clone().filter(|candidate| {
                candidate.correction
                    || tone != Tone::Neutral
                    || self.personal.preferred_completion(
                        tone,
                        &request.previous,
                        request.prefix,
                        &candidate.label,
                    )
            });
            let mut predictions: Vec<_> = result
                .words
                .iter()
                .filter(|word| !self.personal.ignored(word))
                .map(|word| request.candidate(word))
                .collect();
            let existing = SLOT_PRIORITY.into_iter().filter_map(|i| {
                self.slots[i]
                    .clone()
                    .filter(|candidate| priority.as_ref() != Some(candidate))
            });
            if tone != Tone::Neutral {
                predictions.extend(existing);
                predictions.sort_by(|a, b| {
                    let score = |candidate: &crate::predictor::Candidate| {
                        self.predictor.tone_score(
                            tone,
                            &request.previous,
                            &candidate.label.to_lowercase(),
                            &self.personal,
                        )
                    };
                    score(b).total_cmp(&score(a))
                });
            } else {
                predictions.extend(existing);
            }
            let limit = self.slots.iter().flatten().count().max(1);
            let slots = ranked_slots_with_limit(priority, predictions, limit);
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

pub fn run(options: Options) -> Result<()> {
    let connection = Connection::connect_to_env().context("Connecting to the Wayland session")?;
    let (globals, mut queue) = registry_queue_init::<State>(&connection)?;
    let qh = queue.handle();
    let seat: wl_seat::WlSeat = globals.bind(&qh, 5..=8, ())?;
    let _clipboard_device = globals
        .bind::<data_manager::ExtDataControlManagerV1, _, _>(&qh, 1..=1, ())
        .ok()
        .map(|manager| {
            let device = manager.get_data_device(&seat, &qh, ());
            manager.destroy();
            device
        });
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
        grab_state: GrabForwarding::default(),
        keyboard: None,
        pending: Pending::default(),
        surrounding: None,
        expect_edit: None,
        field: Field::Protected,
        clipboard: Clipboard::default(),
        private: false,
        email_touched: false,
        active: false,
        allowed: false,
        caret_valid: false,
        unavailable: false,
        serial: 0,
        awaiting_text: false,
        word_key_pending: false,
        feedback: Feedback::default(),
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
        pointer_position: None,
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
        if state.clipboard.step() {
            state.refresh_current();
        }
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
            libc::pollfd {
                fd: state.clipboard.poll_fd(),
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
                state.pending.field = Some(match (hint, purpose) {
                    (WEnum::Value(hint), WEnum::Value(purpose))
                        if !hint
                            .intersects(ContentHint::HiddenText | ContentHint::SensitiveData) =>
                    {
                        match purpose {
                            ContentPurpose::Normal | ContentPurpose::Alpha => Field::Text,
                            ContentPurpose::Email => Field::Email,
                            ContentPurpose::Url => Field::Url,
                            _ => Field::Protected,
                        }
                    }
                    _ => Field::Protected,
                });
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
            } => match Keyboard::read_keymap(fd.as_fd(), size) {
                Ok(raw) => {
                    state.keyboard = Keyboard::from_keymap_bytes(&raw)
                        .map_err(|error| eprintln!("caret xkb: {error}"))
                        .ok();
                    if state.grab_state.on_keymap(raw) {
                        state.virtual_keyboard.keymap(
                            wl_keyboard::KeymapFormat::XkbV1 as u32,
                            fd.as_fd(),
                            size,
                        );
                    }
                }
                Err(error) => {
                    eprintln!("caret xkb: {error}");
                    state.keyboard = None;
                    if state.grab_state.on_keymap_fallback() {
                        state.virtual_keyboard.keymap(
                            wl_keyboard::KeymapFormat::XkbV1 as u32,
                            fd.as_fd(),
                            size,
                        );
                    }
                }
            },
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
                if state.grab_state.on_modifiers(mods_depressed) {
                    state.virtual_keyboard.modifiers(
                        mods_depressed,
                        mods_latched,
                        mods_locked,
                        group,
                    );
                }
                state.release_inactive_grab();
            }
            grab::Event::Key {
                time,
                key,
                state: WEnum::Value(key_state),
                ..
            } => {
                let pressed = key_state == wl_keyboard::KeyState::Pressed;
                if pressed {
                    if !state.grab_state.can_handle_press() || state.grab_state.is_consumed(key) {
                        return;
                    }
                    let action = state
                        .keyboard
                        .as_ref()
                        .and_then(|keyboard| keyboard.action(key));
                    if action.is_some_and(|action| state.handle_action(action)) {
                        state.grab_state.mark_consumed(key);
                        return;
                    }
                    if state.selected.take().is_some() {
                        state.dirty = true;
                    }
                    if state.grab_state.mark_forwarded(key) {
                        if state.allowed
                            && !state
                                .keyboard
                                .as_ref()
                                .is_some_and(|keyboard| keyboard.is_modifier(key))
                        {
                            state.awaiting_text = true;
                            state.word_key_pending = state
                                .keyboard
                                .as_ref()
                                .is_some_and(|keyboard| keyboard.is_word_key(key));
                        }
                        state.virtual_keyboard.key(time, key, key_state as u32);
                    }
                } else if state.grab_state.on_key_release(key) {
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
        match event {
            wl_pointer::Event::Enter {
                surface,
                surface_x,
                surface_y,
                ..
            } if surface == state.surface => {
                state.pointer_position = Some((surface_x, surface_y));
            }
            wl_pointer::Event::Motion {
                surface_x,
                surface_y,
                ..
            } => {
                state.pointer_position = Some((surface_x, surface_y));
            }
            wl_pointer::Event::Leave { .. } => {
                state.pointer_position = None;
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
                    .zip(state.pointer_position)
                    .and_then(|((offer, layout), (x, y))| {
                        layout.slot_at(x, y).map(|slot| (offer.view.revision, slot))
                    });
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

delegate_noop!(State: ignore data_manager::ExtDataControlManagerV1);

impl Dispatch<data_offer::ExtDataControlOfferV1, OfferTypes> for State {
    fn event(
        _: &mut Self,
        _: &data_offer::ExtDataControlOfferV1,
        event: data_offer::Event,
        types: &OfferTypes,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let data_offer::Event::Offer { mime_type } = event {
            types.add(mime_type);
        }
    }
}

impl Dispatch<data_device::ExtDataControlDeviceV1, ()> for State {
    fn event(
        state: &mut Self,
        device: &data_device::ExtDataControlDeviceV1,
        event: data_device::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        match event {
            data_device::Event::Selection { id } => {
                state.clipboard.selection(id);
                if state.allowed && !state.private {
                    state.clipboard.start();
                    state.refresh_current();
                }
            }
            data_device::Event::PrimarySelection { id: Some(offer) } => offer.destroy(),
            data_device::Event::Finished => {
                device.destroy();
                state.clipboard.selection(None);
                state.refresh_current();
            }
            _ => {}
        }
    }

    wayland_client::event_created_child!(State, data_device::ExtDataControlDeviceV1, [
        data_device::EVT_DATA_OFFER_OPCODE => (data_offer::ExtDataControlOfferV1, OfferTypes::default())
    ]);
}

#[cfg(test)]
mod tests {
    use super::GrabForwarding;

    #[test]
    fn release_for_key_pressed_before_grab_is_forwarded() {
        let mut grab = GrabForwarding::default();
        assert!(grab.on_keymap(b"xkb-keymap\0".to_vec()));
        // Ctrl (29) and T (20) were already pressed before text_input activated.
        assert!(grab.on_modifiers(4));

        // Releasing T and Ctrl after the grab started must still forward releases.
        assert!(grab.on_key_release(20));
        assert!(grab.on_key_release(29));
        assert!(grab.on_modifiers(0));
        assert!(grab.should_release_grab(false));
    }

    #[test]
    fn release_for_consumed_key_is_not_forwarded() {
        let mut grab = GrabForwarding::default();
        assert!(grab.on_keymap(b"xkb-keymap\0".to_vec()));
        assert!(grab.can_handle_press());

        grab.mark_consumed(15); // Tab
        assert!(!grab.on_key_release(15));
        assert!(grab.should_release_grab(false));
    }

    #[test]
    fn inactive_grab_waits_for_modifier_release_before_releasing() {
        let mut grab = GrabForwarding::default();
        assert!(grab.on_keymap(b"xkb-keymap\0".to_vec()));
        assert!(grab.mark_forwarded(29));
        assert!(grab.on_modifiers(4));

        // Focus leaves text input while Ctrl is still held.
        assert!(!grab.should_release_grab(false));

        // Key(Ctrl, Released) empties `forwarded`, but Modifiers(0) arrives right after.
        assert!(grab.on_key_release(29));
        assert!(!grab.should_release_grab(false));

        // Modifiers(0) is still forwarded and then the grab is released cleanly.
        assert!(grab.on_modifiers(0));
        assert!(grab.should_release_grab(false));
        grab.on_grab_released();
        assert!(!grab.can_handle_press());
    }

    #[test]
    fn identical_keymap_is_not_resent_across_grabs() {
        let mut grab = GrabForwarding::default();
        assert!(grab.on_keymap(b"us-keymap\0".to_vec()));
        grab.on_grab_released();

        assert!(!grab.on_keymap(b"us-keymap\0".to_vec()));
        assert!(grab.can_handle_press());
        assert!(grab.on_keymap(b"de-keymap\0".to_vec()));
    }

    #[test]
    fn release_still_forwards_after_grab_reset_while_vk_has_keymap() {
        let mut grab = GrabForwarding::default();
        assert!(grab.on_keymap(b"us-keymap\0".to_vec()));
        grab.on_grab_released();

        assert!(!grab.can_handle_press());
        assert!(grab.on_key_release(41)); // Backtick released mid-transition
    }
}
