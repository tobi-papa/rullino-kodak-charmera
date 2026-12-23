# Rullino for Kodak Charmera

A Mac app that shows, sorts and imports the photos and videos of the Kodak Charmera.

**[Download Rullino for Mac](https://github.com/tobi-papa/rullino-kodak-charmera/releases/latest/download/Rullino-for-Kodak-Charmera.dmg)** · macOS 14 or later, Apple silicon and Intel · [Italiano](#italiano)

**[Open Rullino on iPhone](https://rullino.tobiaspaparelli.eu/)** · iOS 18.4 or later, no App Store

## Install

1. Open `Rullino-for-Kodak-Charmera.dmg` and drag Rullino to Applications.
2. Open Rullino. macOS will say it can't verify the app, because it isn't notarized by Apple (that needs a paid developer account). Close the message.
3. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. You only do this once per version.

If you'd rather not trust a download, [build it yourself](#build).

## On iPhone

A web page that works like an app: no App Store, no developer account.

1. Open [the page](https://rullino.tobiaspaparelli.eu/) in Safari, tap **Share**, then **Add to Home Screen**. After the first time it also opens offline.
2. Connect the Charmera with a USB-C cable and turn it on. iPhones with Lightning need a USB adapter.
3. Tap **Choose shots**, find the Charmera under Locations, open its `DCIM` folder and select the new ones; Rullino reminds you of the last you saved. **The whole folder** also works, but the iPhone copies every shot each time, which can take many minutes.
4. Tap **Save to Photos**, then **Save** in the share menu.

It sorts by day, marks what you already saved, fixes dates, converts videos and makes contact sheets, all on the phone: nothing is uploaded. Unlike the Mac app, a web page can't notice the camera by itself, choose an album, or delete from the camera (use the Files app for that).

## What the Mac app does

- Opens when you plug in the Charmera.
- Shows every shot by day, marking what is new and what you already have.
- Imports only the new ones, to a folder you choose and, if you like, to an album in Photos, so iCloud brings them to your iPhone.
- Writes the date inside each photo, and converts videos from AVI to MP4.
- Fixes all the dates at once if the camera's clock was wrong.
- Makes film-style contact sheets.
- Deletes shots from the camera, your Mac or both, or frees up the camera by removing what is already imported.

Importing never changes the camera. Only deleting does: it always asks first, and warns you about shots that aren't on your Mac yet. Deleting from the camera is permanent; on the Mac, files go to the Trash. Nothing leaves your Mac, apart from what your own iCloud Photos syncs.

## Why the order gets scrambled

- Some Charmeras write dates in a broken format. Others write none, so the only date is the file's own, which is easily lost when copying.
- Videos hold about 20 real frames per second and reach 30 by repeating some in the file's index only. Converters that ignore the index produce sped-up video.

## Build

Needs Xcode.

    ./build.sh install    # build, copy to Applications, open
    ./build.sh dmg        # build dist/Rullino-for-Kodak-Charmera.dmg
    swift test

The iPhone page is in `docs`, plain JavaScript with nothing to build or install. GitHub Pages serves that folder.

    node --test Tests/web/core.test.mjs
    node Tests/web/e2e.mjs    # needs Playwright and FFmpeg

`Sources/RullinoCore` reads, repairs, converts and imports, with no Mac-only code. `Sources/Rullino` is the app.

To uninstall, turn off "Open Rullino when I connect the Charmera" in Settings, then delete the app.

## Italiano

Rullino mostra, ordina e importa foto e video della Kodak Charmera. L'app è in italiano e in inglese.

1. [Scarica Rullino](https://github.com/tobi-papa/rullino-kodak-charmera/releases/latest/download/Rullino-for-Kodak-Charmera.dmg), apri il file e trascina Rullino in Applicazioni.
2. Apri Rullino. macOS dirà che non può verificare l'app, perché non è autenticata da Apple (serve un account sviluppatore a pagamento). Chiudi il messaggio.
3. Vai in **Impostazioni di Sistema › Privacy e sicurezza**, scorri in basso e premi **Apri comunque**. Serve una sola volta per versione.

### Su iPhone

Rullino per iPhone è una pagina web che funziona come un'app: niente App Store, niente account sviluppatore. Serve iOS 18.4 o successivo.

1. Apri [la pagina](https://rullino.tobiaspaparelli.eu/) in Safari, premi **Condividi**, poi **Aggiungi alla schermata Home**. Dopo la prima volta si apre anche senza rete.
2. Collega la Charmera con un cavo USB-C e accendila. Gli iPhone con Lightning richiedono un adattatore USB.
3. Premi **Scegli gli scatti**, trova la Charmera tra le Posizioni, apri la cartella `DCIM` e seleziona quelli nuovi; Rullino ti ricorda gli ultimi che hai salvato. Puoi anche scegliere **Tutta la cartella**, ma l'iPhone ricopia ogni volta tutti gli scatti e può metterci parecchi minuti.
4. Premi **Salva in Foto**, poi **Salva** nel menu di condivisione.

Tutto avviene sul telefono. La pagina non può eliminare gli scatti dalla Charmera: per quello usa l'app File.

### Eliminare gli scatti (Mac)

L'importazione non modifica la Charmera. Puoi eliminare gli scatti dalla camera (definitivo) o dal Mac (vanno nel Cestino): l'app chiede sempre conferma e avvisa se qualcosa non è ancora salvato.

## Credits

Inspired by [kodak-charmera-exif-fixer](https://github.com/RAIT-09/kodak-charmera-exif-fixer) by RAIT-09, which documented the broken dates. Rullino shares no code with it.

This is an unofficial project, not affiliated with Kodak or the maker of the Charmera. [MIT license](LICENSE).
