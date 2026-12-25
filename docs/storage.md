# Presets and storage

Keep your working preferences familiar, wherever you sit down.

## Presets

In **Settings → Storage**, choose **Save preset**. Give the JSON file a name and keep it locally or in a synced folder.

On another Mac, choose **Load preset** and review the import. Appearance, editing, search, citation and panel preferences travel with it. Reopen a workspace to apply saved panel widths.

Accounts, credentials, document paths and the library location stay local. A preset transfers preferences when loaded. It does not synchronise them automatically.

## Set up the first Mac

remile keeps storage on this Mac by default. Choose **Settings → Storage → Change → Set Up iCloud Drive…** to open or create your iCloud `remile` folder. Choose **Move Storage…** for Dropbox or another folder. A move keeps your previous files and takes effect on restart.

| Data | Where it goes |
| --- | --- |
| Recent files and ordinary documents | Recent items are kept on this Mac. PDF, Markdown, Writer and local LaTeX files stay where you save them. |
| Shelter | Notes are saved as Markdown files in `Shelter` inside remile storage. [Writing and syncing notes](workspace/shelter.md) |
| Reference | The catalogue, attachments and PDF edits travel together in the same folder. |
| Overleaf | Account labels, project names and tags travel with storage. Sign in or enter a Git token on each Mac. Overleaf syncs the manuscript through Git. |
| Search and preferences | The search index is stored on this Mac. Use a preset to carry preferences to another Mac. |

## Connect another Mac

On a new Mac, use **Set Up iCloud Drive…** to reconnect iCloud storage. For Dropbox or another synced folder, choose **Open Existing Folder…** in Storage, select the same remile folder and reopen the app. Reference metadata and the Overleaf list appear as the provider delivers them. Reference PDFs download when you open them.

Reference is ready to edit when the catalogue has been downloaded and checked. In **Settings → Storage**, turn off **Allow Reference edits** on Macs you use for reading. Wait for sync to finish before editing on another Mac. In Overleaf, reconnect the account on the new Mac and open the project to download its local copy.

If the folder is unavailable, remile asks you to reconnect it. Keep the files you need downloaded before going offline.

[Storage details](details/reference.md#storage-and-other-macs) · [Your files and privacy](privacy.md)
