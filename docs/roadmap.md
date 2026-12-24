# Roadmap

## Ora: release 1.1.0, la prima che vende Chunky Pro (iPhone/iPad, Mac e Apple TV insieme)

Dentro: Chunky Pro (acquisto unico), EPUB di testo, server Kavita, lettura in incognito, tavole doppie
in verticale ruotate o divise. Pro è incluso per chi aveva scaricato Chunky prima e ci aveva letto
qualcosa prima del 10 gennaio 2027.

Prima dell'invio: CI verde, Scripts/check-local.sh verde (test UI compresi), build di
Scripts/release-appstore.sh (mai Xcode Cloud), prodotto `com.scunio.Chunky.pro` inviato insieme alla
versione, testi e screenshot dello Store aggiornati. Dopo il rilascio: provare subito il caso
"utente di prima" in produzione (la sandbox non lo può mostrare). Nessun'altra build gratuita dopo il
passaggio.

## Dopo

- **Icone alternative dell'app** (Pro): grafiche da produrre, voce in Impostazioni › Aspetto.
- **Servizi online facoltativi:** nel codice, spenti finché non sono provati dal vivo (vedi docs/pro-plan.md).

## Da verificare su dispositivo reale (non sono funzioni nuove)

- Widget e Lock Screen su un iPhone vero.
- Ricerca nel testo su altri fumetti (provata solo su Topolino).
- Sincronizzazione delle statistiche tra due dispositivi con la stessa Apple ID.
- Jellyfin: presente nel codice, non provato contro un server.
