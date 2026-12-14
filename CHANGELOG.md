# Changelog

Notes for each release, newest first. `scripts/update-website.sh` turns the
section under `## X.Y.Z` into the Sparkle release notes and into
`website/changelog.html`, so the wording here is what users read in the update
dialog.

## 0.1.5

- **Fixed:** pressing Eject could still be refused in 0.1.4. Changeover now holds a disc only while the Mac's screen is locked, which is the only time macOS throws a disc out by itself. With the screen unlocked, it never blocks an eject.

## 0.1.4

A disc you want out now comes out.

- **Fixed:** Changeover could refuse to let a disc out for up to twenty minutes after it went in, even while it sat waiting for you to choose a film. The eject key, Finder and `diskutil` now always work, except for the first minute after a disc goes in while the screen is locked, which is what keeps the Mac from throwing that disc straight back out.
- **Fixed:** an import that finished soon after its disc went in could fail to eject the disc on its own.

## 0.1.3

Discs with more than one film, extras filed with their film, and a command line for agents.

- **A disc holding several films imports all of them.** Changeover now recognises a double feature, names each film separately, matches each to the right title by runtime and chapter structure, and rips them one after another. A film you already have in Plex is skipped without blocking the others, and you can leave any film out.
- **Two cuts of one film import as editions.** A disc with a theatrical cut and a special edition can bring in both. They go into the film's one folder under different names, so Plex shows them as editions of one movie.
- **Extras go in with their film.** Featurettes, deleted scenes, trailers and other bonus material are filed in the film's own folder, in the folders Plex expects. A bonus disc can add its extras to a film that is already in your library without touching the film itself.
- **Better at working out what a disc is.** It reads the disc's menus when the label is only a stock number, combines several readings of a damaged line, and accepts only what the disc's runtimes can confirm. When you tell it what a disc is, it takes your word for it.
- **`changeoverctl`, a command line for scripts and agents.** It reads the app's state, watches it change, and can choose films and extras, start an import, cancel and eject. While an agent is connected, the window shows that it is in control and Changeover pauses its own automatic choices. Install it from Settings.
- **Settings is split into three panes**, and it no longer crashes when it opens.
- **A disc with nothing to import ejects itself and says why.** Every eject now gives its reason.
- **Fixed:** an update check could interrupt a rip. Sparkle now checks once a day and never while a job is running.

## 0.1.2

The evidence stays on screen, and the notification stops guessing.

- **How a film was identified now stays visible while it rips.** Reading the menus, interpreting the disc's label and matching against TMDB all happen before the encode starts, and used to leave the screen the moment it did. The Ripping step now shows that story the whole way through — which is the only way to notice a wrong film before forty minutes of encoding files it under the wrong name.
- **Fixed:** the success notification said "The disc has been ejected" after every finished rip, whether or not it had. It had no way to know. It now says what actually happened, and says nothing about the disc when the answer is not known.

## 0.1.1

Smart import shows its work.

- **You can watch it think.** Reading a disc's menus, interpreting its label and matching it against TMDB used to happen in silence — a film simply appeared in the list, already chosen. Each step now writes to the log as it happens: how many menu pages Vision is reading and a sample of what it found on each, which rung of the identification ladder is in play, what the on-device model replied, and the candidate films with their runtimes and billed cast. When it declines to choose it says so, and why.
- **Fixed:** the History window's summary card could be clipped at the top and bottom with no way to scroll to either, on a job whose summary carried a long warning. The card now scrolls.

## 0.1.0

First release.

- **Put a disc in.** Changeover finds the feature, works out which film it is,
  rips it, files it where Plex expects, and ejects the disc so you can load the
  next one.
- **Identification** reads the disc's label — most spell the title with the
  spaces removed — and checks it against TMDB by runtime and billed cast. When
  the evidence is thin it suggests rather than deciding.
- **The right part of the disc:** it prefers the widescreen transfer over a
  cropped one, and will not encode a two-minute trailer because the disc called
  it the main title.
- **Plex naming**, always: `Movies/Title (Year) {tmdb-ID}/Title (Year).mp4`,
  with editions for different cuts of the same film.
- **Keeps going on a locked Mac**, including discs inserted after the screen
  locks, which macOS would otherwise eject unread.
