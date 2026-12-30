# Inline completion

Inline completion should support uninterrupted writing in Markdown, LaTeX and Writer. A suggestion is temporary until the writer accepts it. Copilot and Apple Intelligence should share the same presentation and editing controls, while their predictions and availability can differ.

## Interaction

- Place the suggestion at the insertion point in a subdued style. Preserve the surrounding text and the insertion point while it is visible.
- Continue matching the visible suggestion as the writer types. Backspacing through recently suggested text can restore the remaining suggestion without waiting for another response.
- `Tab` accepts the next word or structured unit. `Option-Tab` accepts the whole visible suggestion when it is safe to do so. Escape dismisses it. Code suggestions currently use atomic acceptance.
- Do not replace existing text silently. Preserve selected text, input-method composition, undo, punctuation, and the closing characters already in the document.
- Reflow existing text when a wrapped preview needs space, then restore the layout on dismissal. Do not cover manuscript text with a floating suggestion.
- If a full prose suggestion cannot fit safely, show an acceptably sized first unit when possible and continue after acceptance. Never accept a portion that was not visible.
- Discard responses that belong to a different document, selection, provider or editing context. A delayed response may follow matching text that was typed while it was pending.
- After a single click places the caret in source text, both providers can request a suggestion in Markdown and LaTeX. Context checks may still decide that no completion is appropriate.

## LaTeX contexts

| Context | Intended behaviour |
| --- | --- |
| Prose and `itemize` | Offer prose at the caret and preserve list commands and closing environments. |
| Inline and display maths, including `align` | Offer mathematical source without turning the formula into a prose list. Keep the existing delimiters and following source. |
| `\text{...}` inside maths | Treat the argument as prose while preserving the surrounding formula. |
| Command and package arguments | Respect the argument's role. Do not treat a citation key, path or package option as ordinary prose. |
| Comments and verbatim text | Do not treat commented or literal delimiters as active maths. |

Maths validation must be conservative. A valid completion may close maths and continue in prose, or deliberately use `\text{...}`. Heuristics cannot establish mathematical correctness and should not block an expression merely because its notation is unfamiliar.

## Source indentation

Overleaf Community's source editor aligns visual continuation lines with the leading spaces or tabs of the logical source line. Its line-wrapping extension counts tab stops and limits indentation to 90% of the editor width. This is a display rule: it does not add spaces to the source. Overleaf's newline indentation service separately retains the previous line's indentation. remile should preserve this distinction for LaTeX and Overleaf source editing, including nested lists, manual indentation, and narrow panes.

## VS Code comparison

These observations were made on 28 December 2026 in the user's local VS Code with GitHub Copilot. The same temporary `.py` editor was switched to the LaTeX language mode for the LaTeX cases. Suggestions are model outputs and can vary; these examples are observations, not a guarantee of future behaviour.

| Scenario | Observed behaviour |
| --- | --- |
| Prose after `\item` in `itemize` | A subdued suggestion continued at the caret without a background box. |
| `\item` inside `align` | Copilot still suggested a prose objective. This illustrates that a model suggestion can conflict with the environment. |
| Inline maths after `$E =` | Copilot suggested a fraction, closed maths and continued in prose. |
| A second row in `align` | Copilot suggested a short mathematical continuation. |
| An unfinished partial differential equation | Copilot suggested a divergence term and equality. A separate two-row example continued with subscripts and fractions. |
| A fraction with an existing closing brace | The preview appeared at the caret before the existing brace. Existing text must remain intact when accepting. |
| Existing `\end{align}` on the next line | A short equation appeared at the caret while the closing command and following paragraph remained visible. |
| Prose within an open `\text{...}` | Copilot offered a prose continuation. |
| Partially typed word before existing prose | VS Code displayed a separate inline edit preview on the next line in the observed case, rather than a simple ghost suffix. This is a different interaction from an insertion-only completion. |
| Joined `expgases` in a Python comment | A next-edit preview marked `expgases` in red and proposed `exhaust gases` in green below it. This was a replacement, not an insertion. |
| Partially typed text inside existing parentheses in a Python comment | A green inline edit appeared on the same line and the existing closing punctuation moved to its right. This was an observed model response, not a guarantee of how every suggestion is rendered. |
| A multiline Python function | Multiple suggested lines appeared without an opaque suggestion panel. This was a Python case, not a LaTeX observation. |
| Typing a suggested character, then Backspace | The preview shortened and then restored the corresponding prefix. |
| A non-empty selection | The visible inline suggestion disappeared in the observed case. |
| Escape | The visible preview disappeared. |
| Acceptance on this Mac | In Python mode, `Tab` accepted the full suggestion and `Command-Right` accepted one word. In a maths example written as a Python comment, the first `Command-Right` accepted only a backslash. remile retains its own documented `Tab` and `Option-Tab` controls. |

## Verification

Use the native editor tests in `InlineWordCompletionTests` and `CopilotCompletionTests` for both providers, cancellation, delayed responses, surrounding text, LaTeX contexts, wrapping, acceptance and undo. Provider-injected tests verify the shared interaction, not the quality of either live model. Exercise live providers separately when available and record the language mode and context. Verify multiline maths previews and their interaction with existing lines in the actual editor before claiming visual parity with VS Code.

Native editor captures verified that injected Copilot and Apple suggestions use the same wrapped ghost presentation in an `itemize` paragraph, including TeX commands and following source. Other captures verified a multiline maths preview with an existing closing environment and a preview beginning on the next line when the caret is at the right edge. Dismissal and undo were also checked for the multiline case. These are individual layout cases, not a complete visual comparison. Long maths suggestions, including a single wrapped line, can be shown and accepted in visible segments. When a suggestion or its next segment has no room, it remains pending until the viewport changes, unless the editing context changes or the writer dismisses it. This behaviour is tested for prose from both providers and maths. Atomic suggestions are currently limited to 65,536 UTF-16 units. No opaque fallback panel is used.

An authenticated remile Copilot smoke check on 28 December 2026 returned suggestions before existing punctuation and after a partially typed word. It returned no suggestion for one joined-word case (`exp|gases`); a provider may abstain. A separate on-device Apple Intelligence check returned prose and maths suggestions. One maths response repeated its surrounding `align` environment and proposed an unrelated expression. The editor removes exact context echoes and rejects certain incompatible text, but neither check establishes mathematical correctness.

Insertion completions preserve the writer's existing characters. Correcting an already typed misspelling is a replacement operation and remains separate from accepting an inline suffix. VS Code's observed next-edit preview is not evidence that remile supports replacement suggestions.

The inline tail can be drawn to the right of its source position when TextKit cannot reflow a partially typed word. Native mouse-event tests cover clicking and dragging within the shifted text while a proposal is visible. This does not establish parity for every input device or selection gesture.
