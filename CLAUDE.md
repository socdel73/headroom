# Headroom

App nativa de macOS (SwiftUI, sense dependències) per alliberar espai. Interfície i documentació en català.

Llegeix `STATUS.md` abans de començar i `MEMORY.md` abans de canviar l'esborrat, els permisos o la signatura.

## Fitxers

- `main.swift`: anàlisi, esborrat, usuaris, `Model`, proves i entrada del programa.
- `ui.swift`: finestra, taula de neteja, panell de la barra superior i captures (`-D SNAPSHOT`).
- `explorer.swift`: explorador del disc de sistema i dels externs, i cel·les comunes de les taules.
- `icon.swift`: genera la icona durant la compilació.

## Ordres

```bash
./build.sh            # compila i prova; deixa l'app a dist/
./build.sh --install  # substitueix /Applications/Headroom.app
./build.sh --dmg      # paquet amb signatura anònima
dist/Headroom.app/Contents/MacOS/Headroom --scan      # analitza, no esborra
dist/Headroom.app/Contents/MacOS/Headroom --volumes   # discos externs detectats
```

Per revisar la interfície sense permís de gravació de pantalla:

```bash
OUT=$(mktemp -d)
swiftc -swift-version 5 -D SNAPSHOT -target arm64-apple-macos14.0 main.swift ui.swift explorer.swift -o "$OUT/snap"
"$OUT/snap" "$OUT"
```

## Regles

- L'app esborra definitivament. No executis mai una neteja real per provar: fes servir `--test`, `--scan` o carpetes temporals.
- Res no s'esborra sense confirmació, i només el que l'usuari ha triat i una anàlisi nova torna a trobar.
- No segueixis enllaços ni surtis del disc. Tota ruta nova passa per `allowed()`.
- Un element nou va desmarcat (`safe: false`) si pot contenir dades que no es regeneren.
- A l'explorador, sigui quin sigui el disc, només es pot esborrar la Paperera de l'usuari.
- Tots els discos comparteixen el mateix disseny de taula, ordenable per columnes.
- El mode `--worker` ha de renunciar a root abans de llegir o esborrar res.
- No cridis `xcrun`: en Macs sense Xcode fa sortir un avís. Fes servir `simctl()`.
- Abans de tancar o instal·lar Headroom, comprova que no hi hagi cap neteja: processos `Headroom --worker` o carpetes `/private/tmp/headroom-*`.
- Compatibilitat mínima: macOS 14, `arm64` i `x86_64`.
- No incloguis correus, rutes personals ni noms de discos al repositori.
- En acabar una feina, actualitza `STATUS.md`. Si hi ha una decisió o lliçó nova, afegeix-la a `MEMORY.md`.
