/// 엔진 내부 상태: 입력 모드, 레이아웃, 오토마타를 관리한다.
use crate::automata::{self, Automata, AutomataResult};
use crate::layout::KeyboardLayout;
use crate::unicode;

/// 입력 모드
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InputMode {
    English,
    Korean,
}

/// 엔진 내부 가변 상태
pub struct EngineState {
    pub mode: InputMode,
    layout: Option<KeyboardLayout>,
    automata: Option<Box<dyn Automata + Send>>,
}

impl Default for EngineState {
    fn default() -> Self {
        Self::new()
    }
}

impl EngineState {
    pub fn new() -> Self {
        EngineState {
            mode: InputMode::English,
            layout: None,
            automata: None,
        }
    }

    /// JSON5 문자열로 레이아웃을 로드하고 오토마타를 생성한다.
    pub fn load_layout(&mut self, json: &str) -> Result<(), String> {
        let layout = KeyboardLayout::from_json(json)?;
        let auto = automata::create_automata(&layout);
        self.layout = Some(layout);
        self.automata = Some(auto);
        Ok(())
    }

    /// 입력 모드를 설정한다.
    ///
    /// 한→영 전환 시 잔여 조합을 flush하고 그 결과(committed)는 버린다.
    /// committed를 client에 적용할 책임은 호출자에게 있다 (`HangulEngine::set_mode` 계약 참조).
    pub fn set_mode(&mut self, mode: InputMode) {
        if self.mode == InputMode::Korean && mode == InputMode::English {
            let _ = self.flush();
        }
        self.mode = mode;
    }

    /// 입력 모드를 토글한다. 한→영이면 flush 결과를, 영→한이면 빈 handled 결과를 반환한다.
    pub fn toggle_mode(&mut self) -> AutomataResult {
        if self.mode == InputMode::Korean {
            let result = self.flush();
            self.mode = InputMode::English;
            result
        } else {
            self.mode = InputMode::Korean;
            AutomataResult::handled(None, None)
        }
    }

    /// 키 레이블을 처리한다.
    pub fn process_key(&mut self, key: &str) -> AutomataResult {
        // 영문 모드: 키를 그대로 committed로 반환 (단독 입력 소스 전략)
        if self.mode == InputMode::English {
            return AutomataResult::handled(Some(key.to_string()), None);
        }

        let (layout, automata) = match (&self.layout, &mut self.automata) {
            (Some(l), Some(a)) => (l, a),
            _ => return AutomataResult::not_handled(),
        };

        let ch = match layout.map_key(key) {
            Some(ch) => ch,
            None => {
                // 레이아웃에 없는 키 → 현재 조합 확정 후 패스스루
                let mut result = automata.flush();
                result.handled = false;
                return result;
            }
        };

        // 비자모 문자 (숫자, 기호 등): 오토마타를 거치지 않고 직접 처리
        if !unicode::is_korean_jamo(ch) {
            let flush = automata.flush();
            let mut committed = flush.committed.unwrap_or_default();
            committed.push(ch);
            return AutomataResult::handled(Some(committed), None);
        }

        automata.process(ch, layout)
    }

    /// 백스페이스 처리
    pub fn backspace(&mut self) -> AutomataResult {
        if self.mode == InputMode::English {
            return AutomataResult::not_handled();
        }
        match &mut self.automata {
            Some(a) => a.backspace(),
            None => AutomataResult::not_handled(),
        }
    }

    /// 현재 조합을 확정한다.
    pub fn flush(&mut self) -> AutomataResult {
        match &mut self.automata {
            Some(a) => a.flush(),
            None => AutomataResult::handled(None, None),
        }
    }

    /// 현재 조합을 폐기한다.
    pub fn reset(&mut self) {
        if let Some(a) = &mut self.automata {
            // flush하고 결과를 버린다
            let _ = a.flush();
        }
    }
}
