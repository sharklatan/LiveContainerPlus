# LiveContainerPlus

**LiveContainerPlus builds on the latest fixes from official LiveContainer, with extra features by SharkLatan — packaged as our own layer over clean upstream and updatable from this repository.**

## 🌱 How the idea started

LiveContainer is already a great tool on its own: install unlimited apps inside a single container, without fighting the 3-app limit. Even more so for people coming from TrollStore who had to leave it behind — TrollStore depends on the iOS version and the device, so after an iOS update or a new phone they lost the tweaks they had installed. LiveContainer survived that move intact. What it did not have was a way to bring those tweaks along.

For a long time the idea kept growing: a feature request was opened upstream asking for support for importing existing jailbreak tweaks. It was declined on the grounds that LiveContainer is made for regular users, not developers, and that it was fine as it was.

That “no” is exactly why this fork exists. The obvious alternative — wait until every tweak author compiles LiveContainer-specific binaries — was never realistic. Even the rootless jailbreak ecosystem took years to mature; imagining a whole new ecosystem just for LiveContainer would mean almost nobody benefits, and only a tiny share of users ever would.

So instead I took the route that TrollFools and similar TrollStore-era tools had already proven: take the tweaks that already exist, extract them from their `.deb` packages, patch their Mach-O load commands, sign them, and load them inside the guest app. TrollStore tools and LiveContainer share a lot of Mach-O groundwork, so the technique transferred well. Patching the dylibs was only half the discovery — the other half was bundles: tweaks look up their resource bundles at absolute jailbreak paths that do not exist inside a guest app, so bundles simply could not run. Something upstream considered a design flaw that could not be fixed. The Plus layer fixes it with a runtime redirector that maps those jailbreak paths onto the real files inside the tweak folder.

Is it as powerful as TrollStore? No — everything here runs sideloaded, with a personal certificate and all the limits that brings. But it works today, for regular users, with the tweaks people already have.

## 🧩 How it works — the Plus layer

- 🧱 **Our own layer over LiveContainer:** every custom feature lives in `Plus/` as small patches over clean upstream, and the main Plus branch is regenerated from upstream + that layer.
- 🔁 **Automatic sync + nightly:** official fixes are integrated by re-applying the layer and building nightly; if a patch stops applying, the sync fails loudly instead of breaking silently.
- 📱 **SideStorePlus built in:** one combined build signs and installs without a PC, with SharkLatan's Plus source already included.
- 📦 **Bring your tweaks:** a full `.deb` importer (metadata, architecture, dependencies, complete payload) and an extractor that pulls injected tweaks out of already-sideloaded apps into a new folder, an existing one, or the global folder.
- 💉 **Selected-folder injection:** each app receives only the shared, preloaded substrate, TweakLoader, and its selected folder including subfolders — never every tweak everywhere.
- 🔗 **Bundles fixed at runtime:** absolute jailbreak paths are redirected to the real files in the tweak folder, so resource bundles execute as if installed.
- ✍️ **Signed recursively, correctly:** every nested Mach-O is signed at any depth, while symlinks into the app bundle are left untouched.
- 🔔 **Badges per app:** the app list shows which guest app each notification count belongs to, not just the total on LiveContainer's icon.
- 🔄 **Updates from here:** the Plus source is served from this repository with the same bundle ID `com.kdt.livecontainer`, so updates preserve your data.

## ⬇️ Download

- **Nightly (combined LiveContainer+SideStore):** [Releases](https://github.com/sharklatan/LiveContainerPlus/releases/tag/nightly) — direct IPA: https://github.com/sharklatan/LiveContainerPlus/releases/download/nightly/LiveContainer%2BSideStore.ipa
- **Plus source for SideStore:** `https://github.com/sharklatan/LiveContainerPlus/releases/download/1.0/apps_ss_lc.json` (already built into SideStorePlus; install from **Browse**, not direct “Install from URL”).

## 🙏 Credits

Based on [LiveContainer](https://github.com/LiveContainer/LiveContainer). Plus layer by [SharkLatan](https://sharklatan.com) — [𝕏](https://x.com/sharklatan) · [YouTube](https://www.youtube.com/@SharkLatan)
