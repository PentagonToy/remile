# AI and writing

Choose Manual, Apple Intelligence or ChatGPT in AI settings or the toolbar. Apple Intelligence runs on this Mac. ChatGPT uses an eligible connected account. Luna is the initial model when available. Manual disables model assistance and retains system spelling.

## Connections and usage

Connect ChatGPT through its sign-in flow. Credentials stay in macOS Keychain. A connection dot indicates that sign-in or unlock needs attention. Unlock connection requests Keychain access. Restarting clears the in-memory unlocked connection. App signing changes can require macOS approval again.

Automatic fallback optionally uses Apple Intelligence when ChatGPT is unavailable. With fallback off, requests report the unavailable service. The preferred provider remains selected.

No separate API bill from remile. Your ChatGPT plan and credit settings apply. remile. does not purchase credits. The daily app limit defaults to 100 requests and measures remile. activity, not the account’s remaining allowance. Check ChatGPT Settings → Usage for account usage. See OpenAI’s [account guidance](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions) and [usage interface guidance](https://developers.openai.com/siwc/ui-ux-guidelines).

ChatGPT requests are serialised. Repeated writing suggestions use bounded session caches. A ChatGPT allowance error pauses ChatGPT requests. LaTeX repair requires an explicit request and review before applying.

**GitHub Copilot usage** counts evidence and LaTeX requests separately on this Mac. They share a daily limit of 100 by default, adjustable in Settings → AI. A search can use several requests. Attempts count when remile sends a prompt, even if the response fails. Cached suggestions and word completion do not count. Token totals include only counts reported by the SDK. These figures do not measure GitHub charges or remaining credits.

## Writing

Select up to 2,000 characters of prose and choose Proofread with the selected provider. Review the replacement, apply it or dismiss it. Code, maths and TeX commands are excluded. Select a word and right-click for macOS spelling corrections. Undo restores the source.

Automatic spelling and grammar underlines use macOS. Double-click a misspelled word in Markdown or LaTeX to see spelling suggestions below it. Choose a suggestion to replace the word.

Word completion is on by default in LaTeX, Overleaf, Markdown, Shelter and Writer. After three letters, a clear match in nearby text can appear without waiting for AI. The active AI provider can suggest a word after one letter.

Prose suggestions fit on one line and contain up to three words, excluding *a*, *an*, and *the*. remile uses Copilot when selected and online. Apple Intelligence can provide suggestions when Copilot is deselected or offline on supported Macs. Press Tab to accept one word at a time, Option-Tab to accept the full visible suggestion or Escape to dismiss it. In a Writer table, Tab moves to the next cell when there is no suggestion to accept. Change **Word completion** under **Settings → AI → AI assistance**.

In LaTeX, Copilot can suggest multiline code in package declarations, macro definitions, and equations. Tab accepts the code edit as a unit. In prose, remile can reuse an acronym or a list of inline quantities from matching nearby text and preserves its spelling and TeX notation, including forms such as `DNS` or `\ac{DNS}`.

LaTeX command completion also reads declarations in the project and in packages found through the configured TeX installation. It includes recognised command signatures and environment names and works offline.

LaTeX diagnostics offer Suggest fix. The proposal must match the unchanged source before it can be applied. Compilation guidance can also send bounded error summaries and package lookup results to ChatGPT on request, without source buffers. It displays advice and optional commands for review.

## Document questions

In Search, [Find evidence](../workspace/search.md#find-evidence-for-a-sentence) sends your sentence and matching excerpts to ChatGPT or GitHub Copilot. A single search can use several requests. Press Return in the search field for a local search. See [Privacy](../privacy.md) for what leaves your Mac.

Ask sends the question and selected document evidence to the chosen provider. Cloud evidence is limited to 64,000 UTF-8 bytes, with up to eight earlier turns and 20,000 bytes of conversation context. PDFs up to 96 pages include all extracted text when it fits. Otherwise relevant excerpts are selected. Longer indexed PDFs can reuse matching file-scoped library passages and neighbouring pages. Missing or stale indexes use direct retrieval. Device requests use smaller context budgets.

Explicit selections and relevant visible pages take priority. Source links return to the passage. Evidence is extracted text. It does not cover every page image or establish that an answer or formula is correct. Low, Mid and High select response budgets.

Document passages are treated as evidence rather than instructions. Source edits must match the current text and remain undoable. remile. requests do not create ChatGPT conversation history.

## Working without a connection

Local projects, compilation and keyword search stay available without an internet connection. ChatGPT requires a connection. Overleaf retries when the connection returns.


LaTeX diagnostics put document structure and dependency failures before ordinary source errors, unresolved references and layout warnings. Equally ranked items retain compiler order. A visibly missing backslash before `documentclass` in the main preamble receives a source-linked check-first entry after a failed build. This is a rule-based candidate, not a general proof of causality. All compiler diagnostics remain available and Terminal preserves the raw log.

LaTeX repair requests include the selected diagnostic, the leading cause candidates, the earliest compiler errors and a bounded main-file preamble. When there is an earlier structural failure, the editable excerpt follows that failure. The prompt asks for evidence before a minimal repair and prohibits replacing custom macros merely to suppress symptoms. If evidence is insufficient, the explanation can be shown without an applicable edit. Suggestions are invalidated when source buffers, the main file or the build log change. No extra model call is made for ordering or context preparation.


Double-click a passage in the compiled PDF to return to its LaTeX source. SyncTeX provides the line, and a nearby text match can select the word. Ambiguous or non-text passages keep the line jump. This navigation does not make an AI request.
