# TV Remote per Samsung legacy

*[English](README.md)*

Telecomando da barra dei menu del Mac per le TV Samsung 2010-2013, quelle con il protocollo di controllo "legacy" sulla porta TCP 55000 (serie C, D, E e F, Smart Hub "Orsay"). Utile quando il telecomando fisico non c'è più.

## Funzioni

- Croce direzionale e OK, Indietro, Exit, Info, Smart Hub, Tools, Source, accensione (spegnimento)
- Tasti colorati A/B/C/D, volume, muto, canali, tastierino numerico
- Invio di testo nei campi della TV (login, ricerche)
- Ricerca delle TV: SSDP più una scansione della porta 55000 sulle reti /24 del Mac e su quelle che scrivi tu (per TV dietro una VLAN o un repeater, dove il multicast non passa)
- Tastiera del Mac a pannello aperto: frecce, Invio = OK, Esc/Backspace = Indietro, H = Smart Hub, T = Tools, I = Info, X = Exit, M = Muto, +/- = volume, PagSu/PagGiù = canale, 0-9
- Interfaccia in italiano o inglese, secondo la lingua del sistema

## Compilare

Bastano i Command Line Tools di Xcode (`xcode-select --install`), macOS 14 o successivo:

```sh
./build.sh
```

L'app viene installata in `~/Applications/TV Remote.app`. È firmata ad-hoc: la prima volta macOS chiede il permesso di accedere alla rete locale.

## Primo collegamento

Apri il pannello, icona ingranaggio, poi **Cerca TV** (o scrivi l'IP). Al primo tasto la TV mostra un popup per autorizzare il telecomando: va confermato col telecomando fisico.

Senza telecomando fisico si può usare un'identità già autorizzata. Per esempio, se la TV è in Home Assistant con l'integrazione `samsungtv` (metodo legacy), si usano nome `HomeAssistant` e ID `ha.component.samsung`.

## Protocollo

Ogni pacchetto è `tipo (1 byte) + lunghezza LE + "iphone.iapp.samsung" + lunghezza LE + payload`.

- Autorizzazione (tipo 0): `0x64 0x00` + nome, ID e nome in base64, ciascuno preceduto dalla lunghezza. Risposta `0x64 0x00 0x01 0x00` = accettato, `0x64 0x00 0x00 0x00` = negato, `0x0a 0x00 …` = in attesa del popup.
- Tasto (tipo 0): `0x00 0x00 0x00` + codice `KEY_…` in base64.
- Testo (tipo 1): `0x01 0x00` + testo in base64.

La connessione resta aperta e si riapre da sola se la TV la chiude.

## Licenza

[MIT](LICENSE)
