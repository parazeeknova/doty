import { spawn } from "node:child_process";
import { Buffer } from "node:buffer";
import { createInterface } from "node:readline";
import {
  CustomEditor,
  type ExtensionAPI,
} from "@earendil-works/pi-coding-agent";
import { matchesKey, wrapTextWithAnsi } from "@earendil-works/pi-tui";

type Candidate = {
  label: string;
  replacement: string;
  range: { start: number; end: number };
};
type Slots = [Candidate | null, Candidate | null, Candidate | null];

type Snapshot = {
  text: string;
  cursor: number;
};

const empty: Slots = [null, null, null];
const keys = ["alt+1", "alt+2", "alt+3"] as const;

export default function dotyCaret(pi: ExtensionAPI) {
  let cleanupEditor: (() => void) | undefined;

  pi.on("session_start", (_event, ctx) => {
    if (!ctx.hasUI || ctx.ui.getEditorComponent()) return;

    ctx.ui.setEditorComponent((tui, theme, keybindings) => {
      cleanupEditor?.();
      const process = spawn("doty-caret", ["--predict-stream"], {
        stdio: "pipe",
      });
      process.stderr.resume();
      process.stdin.on("error", () => {});
      const replies = createInterface({ input: process.stdout });
      let requested: Snapshot | undefined;
      let busy = false;
      let disabled = false;

      class CaretEditor extends CustomEditor {
        slots = empty;
        shown: Snapshot | undefined;

        snapshot(): Snapshot | undefined {
          const text = this.getText();
          const { line, col } = this.getCursor();
          const lines = this.getLines();
          if (
            !text.trim() ||
            text.length > 8192 ||
            line !== lines.length - 1 ||
            col !== lines[line].length ||
            /^\s*[/!]/.test(text)
          )
            return undefined;
          return { text, cursor: Buffer.byteLength(text) };
        }

        refresh(): void {
          const current = this.snapshot();
          if (current?.text !== this.shown?.text) this.slots = empty;
          if (disabled || busy || !current || current.text === this.shown?.text)
            return;

          requested = current;
          busy = true;
          process.stdin.write(JSON.stringify(current) + "\n");
        }

        render(width: number): string[] {
          this.refresh();
          const lines = super.render(width);
          if (!this.slots.some(Boolean) || this.capturesViewportInput)
            return lines;
          const labels = this.slots.map((item) => item?.label || " ");
          const bar = wrapTextWithAnsi(labels.join(" │ "), width);
          return [...bar.map((line) => this.borderColor(line)), ...lines];
        }

        handleInput(data: string): void {
          const index = keys.findIndex((key) => matchesKey(data, key));
          const candidate = index < 0 ? null : this.slots[index];
          const current = this.snapshot();
          if (
            candidate &&
            current &&
            current.text === this.shown?.text &&
            !this.capturesViewportInput &&
            candidate.range.end === current.cursor
          ) {
            const prefix = Buffer.from(current.text)
              .subarray(0, candidate.range.start)
              .toString("utf8");
            this.setText(prefix + candidate.replacement);
            this.refresh();
            tui.requestRender();
            return;
          }
          super.handleInput(data);
          this.refresh();
        }
      }

      const editor = new CaretEditor(tui, theme, keybindings);
      const disable = () => {
        disabled = true;
        editor.slots = empty;
        tui.requestRender();
      };
      process.on("error", disable);
      process.on("close", disable);
      replies.on("line", (line) => {
        busy = false;
        if (requested && editor.snapshot()?.text === requested.text) {
          try {
            const slots = JSON.parse(line);
            if (Array.isArray(slots) && slots.length === 3) {
              editor.shown = requested;
              editor.slots = slots;
            }
          } catch {
            disable();
          }
        }
        editor.refresh();
        tui.requestRender();
      });
      cleanupEditor = () => {
        disabled = true;
        replies.close();
        process.kill();
      };
      return editor;
    });
  });

  pi.on("session_shutdown", () => {
    cleanupEditor?.();
    cleanupEditor = undefined;
  });
}
