# Decisions i lliçons

## Espai en disc

- **Les mides poden enganyar.** Chrome deixa còpies `code_sign_clone` que semblen ocupar desenes de GB, però són clons APFS. Per això es mostra «fins a» i, després d'esborrar, l'espai real guanyat.
- **Chrome torna a baixar components i el model d'IA** després d'esborrar-los. L'espai guanyat pot no durar si no es desactiva l'opció a Chrome.
- **No es toca el que gestiona macOS:** `AssetsV2`, actualitzacions pendents ni registres del sistema.
- **Les versions d'iOS s'esborren amb `simctl`**, mai a mà.

## Esborrat

- **És definitiu i no passa per la Paperera**, perquè moure-hi els fitxers no alliberaria espai.
- **Centenars de milers de fitxers petits triguen minuts.** Sense progrés, l'app sembla penjada.
- **Les memòries cau dels contenidors surten desmarcades** (menys Safari): algunes apps hi guarden contingut baixat.
- **Les apps obertes es detecten per nom i identificador.** És prudent, però no veu tots els processos de Terminal. `npx` es comprova a part perquè el poden fer servir servidors MCP.
- **La contrasenya per als elements delicats és una protecció contra errors, no de seguretat.** Només comprova l'administrador: l'esborrat continua fent-se amb els permisos de l'usuari, mai com a root.

## Explorador

- **Només consulta i Paperera**, perquè no es pot saber quins fitxers personals sobren.
- **Discos exclosos:** xarxa (lents), Time Machine i només lectura.
- **El disc de sistema s'explora des de `/System/Volumes/Data`**, no des de `/`: com que no se surt del volum, des de `/` es perdrien carpetes com `AssetsV2`. Les rutes es tradueixen abans d'obrir el Finder.
- **Les mides compten els clons sencers**, i poden superar l'espai real.

## Permisos i signatura

- **L'accés complet al disc depèn de la signatura.** Amb signatura anònima, macOS el lliga a una compilació concreta: pot sortir activat i no funcionar. Cal treure'l amb «−» i tornar-lo a afegir.
- **Un certificat fix conserva el permís**, per això `--install` el fa servir si n'hi ha. Conté dades del titular: no es fa servir mai al DMG.
- **No canviïs l'identificador `studio.local.headroom`:** es perdrien els permisos.
- **No activis el «hardened runtime» sense l'entitlement d'Apple Events**: podria deixar de funcionar el buidatge de la Paperera amb el Finder.
- **Executada des de la Terminal, l'app hereta els permisos de la Terminal.** Que `--test` digui «Accés complet: true» no vol dir que l'app el tingui.
- **`osascript` no transmet la sortida en directe.** El progrés i l'aturada d'un altre usuari van per una carpeta temporal.
- **El registre no es desa**, perquè conté noms de fitxers. El d'un altre usuari passa per aquella carpeta amb permisos `622`: hi pot escriure, però només l'app el llegeix.

## Disseny

- **La taula de neteja agrupa per categories desplegables** i té la columna «Si l'esborres», perquè es vegi la conseqüència abans de marcar.
- **El dipòsit de la icona és l'element central:** el disc a escala. L'ambre és per al que s'esborrarà.
- **Sense `-target`, `swiftc` exigeix la versió de macOS del Mac que compila**, digui el que digui `Info.plist`.
