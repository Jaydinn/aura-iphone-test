# Aura iPhone test

A one-screen test app. It checks whether an app installed with a free Apple ID can hand Apple Music
an exact list of songs, keep them playing with the phone locked, and notice skips.

GitHub Actions builds an unsigned `.ipa`. The song list in this repository is empty on purpose:
`add-songs.py` puts a local list into the built app.
