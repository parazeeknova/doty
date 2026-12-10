//! Bayesian Knowledge Tracing, one deterministic state per concept.
//!
//! Four fixed parameters (init/learn/guess/slip) drive a closed-form
//! posterior update per observed attempt - no LLM judgment involved in
//! the learner model itself. Mastery feeds the hint ladder: proven
//! concepts are skipped, shaky ones get smaller steps.

#[derive(Debug, Clone)]
pub struct BktParams {
    pub init: f64,
    pub learn: f64,
    pub guess: f64,
    pub slip: f64,
}

impl Default for BktParams {
    fn default() -> Self {
        Self {
            init: 0.10,
            learn: 0.15,
            guess: 0.20,
            slip: 0.10,
        }
    }
}

#[derive(Debug, Clone)]
pub struct BktState {
    pub p_known: f64,
    pub observations: i64,
}

impl BktState {
    pub fn new(params: &BktParams) -> Self {
        Self {
            p_known: params.init,
            observations: 0,
        }
    }

    pub fn from_stored(p_known: f64, observations: i64, params: &BktParams) -> Self {
        if p_known.is_nan() {
            Self::new(params)
        } else {
            Self {
                p_known: p_known.clamp(0.001, 0.999),
                observations,
            }
        }
    }

    /// One observed attempt. Standard BKT forward update.
    pub fn observe(&mut self, correct: bool, params: &BktParams) {
        let p = self.p_known;
        let posterior = if correct {
            let num = p * (1.0 - params.slip);
            let den = num + (1.0 - p) * params.guess;
            if den > 0.0 { num / den } else { p }
        } else {
            let num = p * params.slip;
            let den = num + (1.0 - p) * (1.0 - params.guess);
            if den > 0.0 { num / den } else { p }
        };
        self.p_known = (posterior + (1.0 - posterior) * params.learn).clamp(0.001, 0.999);
        self.observations += 1;
    }

    pub fn status(&self) -> &'static str {
        if self.observations == 0 {
            "unseen"
        } else if self.p_known < 0.30 {
            "struggling"
        } else if self.p_known < 0.70 {
            "developing"
        } else if self.p_known < 0.95 {
            "grasped"
        } else {
            "mastered"
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn correct_answers_raise_mastery_wrong_ones_lower_it() {
        let params = BktParams::default();
        let mut state = BktState::new(&params);
        for _ in 0..5 {
            state.observe(true, &params);
        }
        assert!(state.p_known > 0.9, "{}", state.p_known);
        assert_eq!(state.status(), "mastered");

        let mut shaky = BktState::new(&params);
        for _ in 0..4 {
            shaky.observe(false, &params);
        }
        assert!(shaky.p_known < 0.2, "{}", shaky.p_known);
        assert_eq!(shaky.status(), "struggling");
    }

    #[test]
    fn single_lucky_guess_does_not_master() {
        let params = BktParams::default();
        let mut state = BktState::new(&params);
        state.observe(true, &params);
        assert!(state.p_known < 0.5);
    }
}
