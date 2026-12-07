use std::{fs::File, io::Read, os::fd::BorrowedFd, ptr::NonNull};

use anyhow::{Context, Result, ensure};
use xkbcommon_dl::{
    XkbCommon, xkb_context_flags::XKB_CONTEXT_NO_FLAGS,
    xkb_keymap_compile_flags::XKB_KEYMAP_COMPILE_NO_FLAGS,
    xkb_keymap_format::XKB_KEYMAP_FORMAT_TEXT_V1, xkb_state, xkb_state_component,
};

pub struct Keyboard {
    api: &'static XkbCommon,
    state: NonNull<xkb_state>,
}

impl Keyboard {
    fn modifier_active(&self, modifier: &std::ffi::CStr) -> bool {
        unsafe {
            (self.api.xkb_state_mod_name_is_active)(
                self.state.as_ptr(),
                modifier.as_ptr(),
                xkb_state_component::XKB_STATE_MODS_EFFECTIVE,
            ) == 1
        }
    }

    pub fn read_keymap(fd: BorrowedFd<'_>, size: u32) -> Result<Vec<u8>> {
        ensure!(
            size > 1 && size <= 4 * 1024 * 1024,
            "Invalid Wayland keymap size"
        );
        let mut raw = Vec::with_capacity(size as usize);
        File::from(fd.try_clone_to_owned()?)
            .take(u64::from(size))
            .read_to_end(&mut raw)?;
        ensure!(
            raw.len() == size as usize && raw.last() == Some(&0),
            "Invalid Wayland keymap contents"
        );
        Ok(raw)
    }

    pub fn from_keymap_bytes(raw: &[u8]) -> Result<Self> {
        ensure!(
            raw.len() > 1 && raw.len() <= 4 * 1024 * 1024 && raw.last() == Some(&0),
            "Invalid Wayland keymap contents"
        );
        let api = xkbcommon_dl::xkbcommon_option().context("libxkbcommon is unavailable")?;
        // xkbcommon refs the keymap for the lifetime of the resulting state.
        unsafe {
            let context =
                NonNull::new((api.xkb_context_new)(XKB_CONTEXT_NO_FLAGS)).context("xkb context")?;
            let keymap = (api.xkb_keymap_new_from_buffer)(
                context.as_ptr(),
                raw.as_ptr().cast(),
                raw.len() - 1,
                XKB_KEYMAP_FORMAT_TEXT_V1,
                XKB_KEYMAP_COMPILE_NO_FLAGS,
            );
            (api.xkb_context_unref)(context.as_ptr());
            let keymap = NonNull::new(keymap).context("xkb keymap")?;
            let state = (api.xkb_state_new)(keymap.as_ptr());
            (api.xkb_keymap_unref)(keymap.as_ptr());
            Ok(Self {
                api,
                state: NonNull::new(state).context("xkb state")?,
            })
        }
    }

    pub fn modifiers(&self, depressed: u32, latched: u32, locked: u32, group: u32) {
        unsafe {
            (self.api.xkb_state_update_mask)(
                self.state.as_ptr(),
                depressed,
                latched,
                locked,
                0,
                0,
                group,
            )
        };
    }

    pub fn is_modifier(&self, key: u32) -> bool {
        use xkbcommon_dl::keysyms::{
            Alt_L, Alt_R, Caps_Lock, Control_L, Control_R, Hyper_L, Hyper_R, ISO_Level3_Shift,
            ISO_Level5_Shift, Meta_L, Meta_R, Num_Lock, Shift_L, Shift_R, Super_L, Super_R,
        };
        let sym = unsafe { (self.api.xkb_state_key_get_one_sym)(self.state.as_ptr(), key + 8) };
        [
            Alt_L,
            Alt_R,
            Caps_Lock,
            Control_L,
            Control_R,
            Hyper_L,
            Hyper_R,
            ISO_Level3_Shift,
            ISO_Level5_Shift,
            Meta_L,
            Meta_R,
            Num_Lock,
            Shift_L,
            Shift_R,
            Super_L,
            Super_R,
        ]
        .contains(&sym)
    }

    pub fn action(&self, key: u32) -> Option<Action> {
        use xkbcommon_dl::keysyms::{
            _1 as DIGIT_ONE, _2 as DIGIT_TWO, _3 as DIGIT_THREE, BackSpace as BACKSPACE,
            Escape as ESCAPE, Left as LEFT, P as CAPITAL_P, Right as RIGHT, Tab as TAB, Up as UP,
            p as P,
        };
        let active = |name: &std::ffi::CStr| self.modifier_active(name);
        if [c"Control", c"Mod4", c"Mod5"]
            .iter()
            .any(|name| active(name))
        {
            return None;
        }
        let sym = unsafe { (self.api.xkb_state_key_get_one_sym)(self.state.as_ptr(), key + 8) };
        if active(c"Shift") {
            return (active(c"Mod1") && matches!(sym, P | CAPITAL_P)).then_some(Action::Privacy);
        }
        if active(c"Mod1") {
            return match sym {
                DIGIT_ONE => Some(Action::Accept(0)),
                DIGIT_TWO => Some(Action::Accept(1)),
                DIGIT_THREE => Some(Action::Accept(2)),
                BACKSPACE => Some(Action::Forget),
                _ => None,
            };
        }
        match sym {
            UP => Some(Action::Arm),
            LEFT => Some(Action::Move(-1)),
            RIGHT => Some(Action::Move(1)),
            TAB => Some(Action::Tab),
            ESCAPE => Some(Action::Escape),
            _ => None,
        }
    }

    pub fn is_word_key(&self, key: u32) -> bool {
        if [c"Control", c"Mod1", c"Mod4"]
            .iter()
            .any(|name| self.modifier_active(name))
        {
            return false;
        }
        let character = unsafe {
            let symbol = (self.api.xkb_state_key_get_one_sym)(self.state.as_ptr(), key + 8);
            (self.api.xkb_keysym_to_utf32)(symbol)
        };
        char::from_u32(character).is_some_and(|ch| {
            ch.is_alphabetic() || ch.is_ascii_whitespace() || matches!(ch, '\'' | '’')
        })
    }
}

impl Drop for Keyboard {
    fn drop(&mut self) {
        unsafe { (self.api.xkb_state_unref)(self.state.as_ptr()) };
    }
}

#[derive(Clone, Copy)]
pub enum Action {
    Accept(usize),
    Privacy,
    Forget,
    Arm,
    Move(isize),
    Tab,
    Escape,
}
