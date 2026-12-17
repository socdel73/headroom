# Headroom

App de macOS per alliberar espai i veure què ocupa els teus discos. Analitza, et deixa triar i només esborra quan ho confirmes.

![Finestra de Headroom](docs/headroom.png)

> [!WARNING]
> Versió beta. **El que s'esborra no es pot recuperar.** Fes una còpia de seguretat abans i activa «Simulació» per veure què s'esborraria.

## Què pot esborrar

| Categoria | Marcat per defecte | Conseqüència |
|---|---|---|
| Memòries cau d'apps tancades | Sí | Es tornen a crear |
| Memòries cau d'apps de l'App Store | No (Safari, sí) | Poden incloure contingut baixat |
| Registres de més de 14 dies | Sí | Es perd l'historial antic |
| Temporals de més de 3 dies | Sí | Cap, normalment |
| Dades de compilació d'Xcode | Sí | La pròxima compilació triga més |
| Components de Chrome | En part | Chrome els torna a baixar |
| Simuladors d'iOS i les seves dades | No | Cal tornar a baixar-los; les dades es perden |
| Paperera | No | Es perd per sempre |

La mida és una estimació màxima: els clons APFS poden ocupar menys del que sembla.

## Explorar discos

Tria un disc a dalt a l'esquerra per veure quines carpetes ocupen més. Al disc de sistema, prem «Explora». Clica una capçalera per ordenar per nom, mida, data o tipus, i fes doble clic per entrar en una carpeta.

Des de l'explorador, Headroom només pot buidar la teva Paperera; la resta es gestiona des del Finder. No mostra els discos de xarxa, de Time Machine ni de només lectura.

## Registre d'activitat

A baix de la finestra hi ha sempre l'acció en curs. Prem «Registre» (⌘L) per veure què s'ha analitzat, omès, esborrat o fallat. Arrossega'n la vora superior per fer-lo més alt o més baix. El registre no es desa: es perd en sortir de l'app.

## Com et protegeix

- No segueix enllaços simbòlics ni surt del disc de l'usuari.
- Omet les apps obertes que detecta i ho torna a comprovar abans d'esborrar. No detecta tots els processos de Terminal.
- Per netejar un altre usuari demana la contrasenya d'un administrador i tot seguit actua només amb els permisos d'aquell usuari, si no té la sessió oberta.
- Opcionalment, demana la contrasenya d'un administrador abans d'esborrar la Paperera o res que no vingui marcat per defecte. S'activa al panell de la barra superior. Evita errors, però no impedeix esborrar els mateixos fitxers des del Finder.
- No esborra fitxers del sistema.
- No envia dades enlloc.

## Instal·lació

Cal macOS 14 o posterior, amb Apple Silicon o Intel. Provada només en un Mac amb Apple Silicon i macOS 26.

1. Obre el DMG i arrossega Headroom a Aplicacions.
2. No està notaritzada: si macOS la bloqueja, ves a **Privadesa i seguretat** i prem **Obre igualment**.
3. Dona-li **Accés complet al disc** i torna-la a obrir. Potser ho hauràs de repetir després d'una actualització.

## Compilació

Cal Xcode.

```bash
./build.sh            # compila a dist/Headroom.app
./build.sh --install  # compila i substitueix /Applications/Headroom.app
./build.sh --dmg      # crea dist/Headroom.dmg
```

Les proves s'executen a cada compilació. Per analitzar des de la Terminal, sense esborrar res:

```bash
dist/Headroom.app/Contents/MacOS/Headroom --scan
```

## Llicència

[MIT](LICENSE)
