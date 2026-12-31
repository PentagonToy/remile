# Your files and privacy

Your documents stay in the folders you choose. Reading, editing and standard local search need no AI account.

## On your Mac

Reference stores its catalogue and copied PDFs together. Its default folder is `~/Library/Application Support/local.remile.app/Reference`. Settings → Storage can share Reference and the Overleaf project list through a synced folder. Overleaf account labels, project names and tags sync through that provider. Recent files and search data stay on this Mac. Overleaf credentials and working copies stay on each Mac. macOS manages preferences in `~/Library/Preferences/local.remile.app.plist`.

Presets carry supported preferences. They exclude credentials, accounts, document paths and the library location. Search indexes and device caches stay local. Downloaded Markdown images can remain in `~/Library/Caches/local.remile.app/MarkdownImages`, with a 256 MiB HTTP cache capacity. The cache respects source response policies and is not copied into the document or shared Reference storage.

Find, replace and TeX completion use the local editor and project data. Closing Find cancels pending work and releases its result snapshot. No search term or command prefix is sent to a service by these tools.

## When you connect

Questions and selected document context are sent to the AI provider when you submit a request. ChatGPT suggestions use your connected account and its limits. Read [AI and writing](assistant.md) for context boundaries and provider controls.

The Overleaf library reads project names and tags through your web sign-in. Git downloads project files when you choose a project and sends your source changes when you sync. Update checks contact GitHub.

Reference can send a detected DOI or arXiv identifier, or a title you choose to look up, to public bibliographic services. Link lookup contacts the source you provide and may follow advertised PDF links. These lookups keep the contents of your local PDFs on your Mac. Citation suggestions compare your preceding sentence with locally stored titles and abstracts on your Mac.

ScienceDirect sign-in takes place on the publisher or institution’s website. By default, remile uses a temporary browser profile. If you choose **Remember sign-in on this Mac**, WebKit keeps the session in a separate profile on this Mac. remile does not store your password or read your browser’s cookies. Choose **More actions → Forget sign-in** on the ScienceDirect page to clear the saved profile.

**Find references** queries Crossref and OpenAlex for the selected paper and its references. **Citation check** sends cited DOIs to OpenAlex, keeping the manuscript and bibliography files on your Mac.

Surf can send a DOI to public indexes, including OpenAlex and Internet Archive Scholar, to find a PDF. If you save an [optional OpenAlex API key](workspace-layout.md#find-papers-with-surf), remile stores it in Keychain on this Mac. Surf sends the key to the OpenAlex content service only when requesting a fallback copy.

For Aalto access in Surf, sign-in uses a separate Chrome profile on this Mac. Surf transfers only matching Aalto proxy cookies in memory to its temporary WebKit session. It does not read your regular Safari or Chrome profile, and it does not store your password. The separate Chrome profile remains on this Mac for later access.

A library inside Dropbox or iCloud Drive is handled by that provider. Keep it downloaded for offline reading, and edit on one Mac at a time after synchronisation finishes. See [Reference storage](reference.md#storage-and-other-macs).

## This website

This site uses local fonts and adds no analytics, advertising or contact forms. GitHub Pages hosts the site under [GitHub's privacy policy](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

Search keeps its index and reusable cache on this Mac. Keyword search does not upload document content. **Find evidence** can reuse up to four completed reviews held in memory. A cached result uses no network request. For a new review, remile sends your sentence to ChatGPT or, if you select GitHub Copilot for evidence, to GitHub to plan the search. It then automatically sends matching excerpts in batches for screening and review. A search can send more than 24 passages and use multiple requests. Excerpts can contain sensitive text. Choose **Stop** to cancel further work. The request groups passages by source number without adding local file paths. remile reads publication details locally. Removing a folder from Library removes its indexed text and clears the ranking cache.

**Suggest Fix** sends a source excerpt, the main file’s preamble, file names and compiler diagnostics to the provider selected for **LaTeX fixes**. Short files may fit in full. You review the change before applying it. remile keeps up to eight repair results in memory and saves daily request and reported token counts locally.

For evidence search and LaTeX fixes, the Copilot SDK can reuse an existing Copilot CLI sign-in. If GitHub asks you to sign in, remile remembers the account identifier and the SDK manages the credentials. That account can differ from the one used for word completion. Each request uses a separate SDK session with tools disabled. remile asks the runtime to delete the session after processing. An interruption can leave local session data. Signing out of GitHub Copilot in **Settings → AI** clears the saved identifier and signs out of word completion. Shared SDK and CLI credentials remain on this Mac.
