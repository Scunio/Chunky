# Roadmap

## Ora: release iOS 1.0.27 su App Store, per tutti (la 1.0.26 iOS è in vendita, la 1.0.25 Mac è in revisione)

Tutto ciò che c'è oggi è gratuito. Prima dell'invio: CI verde sull'ultimo commit, Scripts/check-local.sh
verde (test UI iPhone e iPad compresi), build caricata e provata su TestFlight, testi e screenshot dello
Store rivisti.

## Release futura: introduzione del pagamento (Chunky Pro)

Le cose che mancano rispetto a Glassy Comics e che aspettano questa release:

- **Acquisto Pro (StoreKit):** prezzo e prodotto da creare in App Store Connect, schermata di acquisto,
  ripristino acquisti. Decidere cosa resta gratuito e cosa è Pro.
- **Icone alternative dell'app** (Pro): grafiche da produrre (con Higgsfield o altro), voce in
  Impostazioni › Aspetto, `alternateIcons` nel progetto.
- **EPUB di testo:** oggi leggiamo solo EPUB a layout fisso (a fumetti). Un lettore di EPUB normali è un
  lavoro grosso: da valutare se va in Pro.
- **Dropbox e OneDrive:** registrare l'app sui portali dei due servizi (account del titolare).
- **Controlli del lettore con la tinta della copertina:** da verificare cosa c'è già.

## Da verificare su dispositivo reale (non sono funzioni nuove)

- Widget e Lock Screen su un iPhone vero.
- Ricerca nel testo su altri fumetti (provata solo su Topolino).
- Sincronizzazione delle statistiche tra due dispositivi con la stessa Apple ID.
- Jellyfin: presente nel codice, non provato contro un server.
