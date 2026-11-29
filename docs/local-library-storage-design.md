# Libreria su iCloud Drive o sul dispositivo

Stato: implementato. Origine: richiesta di un utente con una libreria grande e poco spazio iCloud.

## Cosa fa

- **Impostazioni → Posizione dei fumetti** (iPhone, iPad, Mac): "Salva i nuovi fumetti" in *iCloud Drive* oppure *Su questo dispositivo*. La preferenza è per dispositivo (`UserDefaults`, chiave `libraryLocation`), mai su iCloud KVS.
- Due pulsanti spostano i fumetti esistenti: "Sposta N fumetti su questo dispositivo…" e "Sposta N fumetti su iCloud Drive…". Prima di partire mostrano una conferma con numero, dimensione, quanto c'è da scaricare e lo spazio libero, e spiegano le conseguenze. Se lo spazio non basta, l'operazione si blocca con un avviso.
- La libreria è **mista**: ogni fumetto sa dove sta il suo file. Quelli iCloud degli altri dispositivi restano leggibili anche in modalità "dispositivo".
- Nuova sorgente nella barra laterale e nel menu sorgenti: **Su questo dispositivo**. Compare solo se ci sono fumetti di entrambi i tipi. La scheda info del fumetto mostra la **Posizione**.
- tvOS: nessuna scelta, la libreria è sempre locale.

## Modello

- `ComicEntity.storedOnDevice` (Chunky 5): Bool **opzionale senza default**. Core Data esporta su CloudKit ogni attributo con un valore, anche se `syncable="NO"` (vedi `CloudKitSchemaSeed`), e in Production quel campo non esiste. I record sincronizzati lo lasciano `nil`, quindi non viene mai esportato; solo i record dello store `Local` lo impostano a `YES`. Non va mai assegnato `NO`.
- I fumetti sul dispositivo vanno nello store `Local`, mai sincronizzato. Se restassero nello store sincronizzato, il loro record arriverebbe a dispositivi che non avranno mai il file. Dopo `MissingFileGrace` il rebuild di quei dispositivi li cancellerebbe, la cancellazione tornerebbe indietro e il file verrebbe registrato di nuovo con il progresso azzerato.
- Migrazione: stage leggero `[Chunky 5]` dopo lo stage custom delle copertine (`Chunky 4` non può comparire in due stage). È verificata dal test end-to-end in `PersistenceMigrationTests`, che va lanciato con `-DCHUNKY_RUN_PERSISTENCE_MIGRATION_TESTS`.
- Un record salvato non può cambiare store: `ComicEntity.recreate` crea una copia nell'altro store con gli stessi `id`, `dateAdded`, progresso (`lastReadPage` e `dateLastOpened`), preferito, direzione e copertina, sposta l'indice OCR e cancella l'originale.

## Cartelle

- `LibraryStorage.rootFolderURL()`: libreria condivisa. È il container iCloud se disponibile, altrimenti Documents (come prima).
- `LibraryStorage.deviceRootURL`: Documents, cioè la libreria del dispositivo.
- `storesNewComicsOnDevice` = preferenza "dispositivo" oppure nessun iCloud Drive. Lo usano `importFile` e l'adozione dei file messi in Documents da File o Finder.
- `relativePath` è unico solo nella propria cartella. Dedup, `isRegistered`, `shouldRemoveFile` e la sincronizzazione del progresso distinguono sempre il tipo.

## Rebuild (`performRebuildLibrary`, con `LibraryRoots` iniettabile nei test)

- Fumetti sul dispositivo: confronto con la cartella locale, nessuno stato cloud da attendere. Se manca il file, il record va via dopo la finestra di grazia.
- Fumetti iCloud con iCloud Drive presente: comportamento invariato.
- Fumetti iCloud **senza** iCloud Drive (tvOS, iCloud Drive spento): **mai cancellati** e nascosti dalle liste (`LibraryVisibility`). È la correzione del bug descritto sotto.
- Senza iCloud Drive, i fumetti dello store sincronizzato il cui file è davvero nella cartella del dispositivo (importati qui prima di questa versione) vengono ricreati come fumetti del dispositivo (`convertLegacySharedComicsToDevice`). Succede **una volta sola** (flag `libraryLegacyDeviceConversionDone`). Dopo, un record sincronizzato con lo stesso nome di un file locale appartiene a un altro dispositivo e non va toccato. Anche in quell'unico passaggio vengono saltati i nomi già usati da un fumetto del dispositivo o da un download remoto: su tvOS i download remoti stanno nella stessa cartella. Assorbirli cancellerebbe il fumetto iCloud dell'altro dispositivo, e la cancellazione si propagherebbe ovunque.
- Fase 2 sulla cartella del dispositivo: i file dei download remoti non vengono mai registrati come fumetti del dispositivo, perché hanno già il loro record.
- Fase 2: il container iCloud viene scansionato solo se è la radice condivisa, la cartella del dispositivo solo se i nuovi fumetti vanno lì. In modalità iCloud Documents resta una cartella di arrivo, svuotata dall'adozione.
- La riconciliazione periodica gira ora anche senza iCloud. Prima su iOS e Mac senza iCloud non girava.

## Bug corretto: tvOS e iCloud Drive spento cancellavano la libreria degli altri dispositivi

tvOS sincronizza i record via CloudKit ma non ha mai il container iCloud. Ogni 3 minuti il suo rebuild (`cloudKnownPaths: []`) cancellava, dopo 30 minuti di grazia, i record dei fumetti iCloud di iPhone e Mac. CloudKit propagava la cancellazione, e il rebuild di iPhone e Mac li registrava di nuovo dal file con il progresso azzerato (o recuperato da `RemoteProgressSync`, se c'era). Lo stesso succedeva su iPhone e Mac con iCloud Drive spento, al "Ricostruisci libreria" manuale. Valeva anche al contrario: gli import fatti su tvOS finivano nello store sincronizzato.

## Spostamento (`LibraryViewModel+Location`)

- Un fumetto alla volta sulla coda seriale della libreria, quindi nessuna scansione vede uno spostamento a metà.
- Verso il dispositivo: download se serve, poi `setUbiquitous(false)`. Il file esce da iCloud Drive, libera spazio e sparisce dagli altri dispositivi, e il record viene ricreato nello store `Local`.
- Verso iCloud: `setUbiquitous(true)` con un nome libero se ce n'è già uno uguale nel container. Il record viene ricreato nello store sincronizzato e la dedup lo unisce a quelli degli altri dispositivi.
- I duplicati dello stesso file si spostano una volta sola e si fondono (vince l'ultima lettura).
- Un **journal** (`libraryLocationMoveJournal`) registra il fumetto in transito. Se l'app viene chiusa tra lo spostamento del file e la ricreazione del record, al lancio successivo `finishInterruptedLocationMove` completa l'operazione prima dell'adozione e del rebuild.
- Annullabile tra un fumetto e l'altro. Un errore su un file non ferma gli altri; con lo spazio esaurito si interrompe. Il riepilogo va nelle Impostazioni e in Diagnostica.
- Il lettore aperto su un fumetto spostato passa al nuovo record (stesso `id`).

## Backup

Su iOS Documents è escluso dal backup, e il toggle è stato ritirato di proposito (`RetiredSettings`). Così i fumetti sul dispositivo non consumano quota iCloud nemmeno tramite il backup. Il footer delle Impostazioni lo dice: senza backup, se si elimina l'app vanno persi. Su macOS il toggle Time Machine resta e ora agisce sulla cartella del dispositivo.

## Sincronizzazione del progresso

I fumetti sul dispositivo sono esclusi da `RemoteProgressSync`: la chiave `icloud-library + relativePath` li accoppierebbe a un file diverso con lo stesso nome su un altro dispositivo.

## Test

- `LibraryLocationTests`: modello, rebuild senza iCloud, conversione dei record legacy, cartelle separate, dedup, eliminazione, progresso.
- `LibraryLocationMoveTests`: spostamento nei due sensi, collisioni di nome, duplicati, annullamento, errori, journal, piano.
- `LibrarySourcesTests`: sorgente "Su questo dispositivo".
- `PersistenceMigrationTests`: migrazione da 4 a 5 e flag mai esportato.

Da verificare a mano su dispositivi reali, perché i test non hanno un container iCloud:
1. Su iPhone con iCloud, spostare alcuni fumetti sul dispositivo: spariscono dal Mac e lo spazio iCloud scende.
2. Riportarli su iCloud: ricompaiono sul Mac con il progresso.
3. Apple TV con lo stesso account: i fumetti di iPhone e Mac non spariscono più dopo 30 minuti.
