# Putting the Windows app in the Microsoft Store

The Store signs apps for free, which ends the security warnings and works with Smart App Control. Nothing here has been done yet.

1. Make a developer account at https://partner.microsoft.com/dashboard and reserve the name File Organizer (or a longer one if it's taken).
2. Copy the package name and publisher ID that Partner Center shows.
3. Add a Windows Application Packaging Project next to `windows/src`, point it at `FileOrganizer.csproj`, and put the name and publisher ID in its `Package.appxmanifest`. Ask only for the `runFullTrust` capability, and `internetClient` for the model download.
4. Make the tile pictures from `icon.png`.
5. In the Store version, hide what the Store does itself: the Updates section in Settings, the update banner, and `--install`, `--update` and `--uninstall`. `Windows.ApplicationModel.Package.Current` works only inside a package, so it tells the two versions apart.
6. Check where settings and undo history end up. A packaged app's `%LOCALAPPDATA%` is private to it and is deleted when the app is uninstalled, so the uninstall question about undo history doesn't work there. Say so in the Store description, or keep the history in Documents.
7. Colored folder icons point at files in that private folder. Check that File Explorer can still show them.
8. Build an `.msixupload`, run the Windows App Certification Kit on it, and submit it. In the notes for the testers, explain that the AI needs Ollama and that the app works without it.
