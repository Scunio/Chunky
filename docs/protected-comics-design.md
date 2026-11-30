# Fumetti protetti da codice

Stato: implementato. Origine: lo stesso utente della libreria sul dispositivo. La vecchia Chunky permetteva di proteggere singoli fumetti, mentre fino a questa versione si poteva bloccare solo l'intera app.

## Cosa fa

- **Proteggi con codice** dal menu contestuale del fumetto (griglia, tabella del Mac), dalla scheda info e, su tvOS, dal dettaglio. Si possono proteggere più fumetti insieme con la selezione multipla su iOS e Mac.
- Al posto della copertina compare un lucchetto; il titolo resta visibile e i fumetti non spariscono dalle liste, quindi i conteggi non rivelano niente.
- Per aprirli serve il codice (o Face ID/Touch ID). Un solo sblocco vale per tutti i fumetti protetti finché non esci dall'app: in background si riblocca **sempre**, qualunque sia l'impostazione di blocco automatico dell'app. Anche un avvio a freddo riparte bloccato.
- Il primo "Proteggi" senza un codice fa creare il codice. Questo non attiva il blocco dell'intera app.
- Impostazioni → **Codice e protezione** (prima "Blocco genitori"): codice, Face ID/Touch ID, "Blocca Chunky all'apertura", blocco automatico, numero di fumetti protetti.
- Filtro **Protetti** nella sidebar e nel menu sorgenti dell'iPhone, visibile solo dopo lo sblocco.

È un deterrente, non una cifratura: i file restano visibili in File e nel Finder, e reimportare lo stesso file crea un fumetto nuovo non protetto.

## Decisioni

1. **Per dispositivo.** Il codice è un item Keychain non sincronizzabile e il flag del blocco app sta in `UserDefaults`. Se la protezione si sincronizzasse, arriverebbe su dispositivi senza codice: lì il fumetto sarebbe inapribile oppure non protetto. Per sincronizzarla bisognerebbe sincronizzare anche il codice (iCloud Keychain + insieme di id in `NSUbiquitousKeyValueStore`): è un'evoluzione possibile.
2. **Fuori da Core Data.** `ProtectedComics` tiene in `UserDefaults` un insieme di `ComicEntity.id`. Un attributo sul modello verrebbe esportato su CloudKit anche con `syncable="NO"`, la trappola di `storedOnDevice`.
3. **Un codice, due interruttori indipendenti.** Sbloccare l'app non sblocca i fumetti protetti: un genitore che sblocca Chunky per un bambino non li espone.
4. **La chiave è l'`id`**: `ComicEntity.recreate` lo conserva negli spostamenti tra iCloud Drive e dispositivo, mentre `objectID` e percorso cambiano. Proteggere un fumetto senza `id` gliene assegna uno: è un campo già presente in Production.

## Modello (`Services/ProtectedComics.swift`)

- `ids`, `hints` (`id → "d|percorso"` per il dispositivo, `"s|percorso"` per iCloud) e `missingSince`, protetti da un `NSLock`. Non è `@MainActor` perché `absorbLoser` e il rebuild girano sulla coda della scansione. `isUnlocked` è `@Published` e vive solo sul main thread.
- `setProtected` protegge anche i gemelli dello stesso file (stesso percorso e tipo, non ancora deduplicati). Altrimenti la dedup di un altro dispositivo potrebbe tenere quello non protetto.
- **Dedup su questo dispositivo:** in `absorbLoser`, il vincitore eredita la protezione del perdente. Vale per dedup, gemelli di uno spostamento, adozione e conversione legacy.
- **Dedup su un altro dispositivo:** il perdente protetto sparisce qui via CloudKit. `reconcileProtectedComics` (dopo il rebuild e dopo la dedup da modifica remota) sposta la protezione sulla riga sopravvissuta con lo stesso tipo e percorso, grazie all'hint.
- **Pulizia:** un `id` che non esiste più viene tolto solo dopo 7 giorni (`pruneGrace`, come `MissingFileGrace`). Non si pota mai con un fetch fallito o vuoto: durante un import CloudKit una riga può mancare per poco.
- L'eliminazione esplicita di un fumetto toglie il suo `id`, se nessun'altra riga lo usa (durante uno spostamento due righe condividono l'`id`).

## Codice (`ParentalLock`)

- `hasPasscode` è indipendente da `isEnabled`. Il codice creato dal flusso "Proteggi" non accende il blocco dell'app.
- `removePasscode()` svuota anche i fumetti protetti, così nessun fumetto resta protetto senza codice. La rimozione ora chiede il codice attuale su tutte le piattaforme (prima solo su tvOS) e avvisa quanti fumetti torneranno visibili.
- `lockIfNeeded()` e il passaggio in background (`ChunkyApp`) chiamano sempre `ProtectedComics.lock()`.
- Il codice è iniettabile (`PasscodeStoring`), così `ParentalLock` si testa senza il Keychain vero.

## Dove si applica

- **Copertine:** `CoverThumbnailCache.image(for:)` esce prima della cache e prima di leggere i byte, quindi la copertina di un fumetto protetto non viene nemmeno decodificata. Le cinque viste che mostrano copertine usano `ProtectedCoverPlaceholder`: griglia (copre anche ricerca, preferiti, Novità di tvOS e la scheda "Continuare con:"), In lettura, Novità, In lettura su tvOS e dettaglio su tvOS. La tabella del Mac mostra un lucchetto accanto al titolo.
- **Lettore (`ReaderView`):** se il fumetto è protetto e la sessione è bloccata mostra il gate, e il contenuto non viene caricato.
  - Passare a un altro fumetto (successivo, popover Novità e In lettura) ripassa dal gate.
  - Il passaggio al sopravvissuto dopo uno spostamento o una dedup (`onHandOverToSurvivor`) no.
  - Proteggere il fumetto aperto non chiude il lettore.
  - Al riblocco il lettore torna al gate e chiude i suoi fogli.
- **Mac:** le finestre del lettore ripristinate al lancio partono bloccate. Il gate non chiede Touch ID mentre è visibile il blocco dell'app, per non far comparire due richieste insieme.
- **iOS:** un fumetto protetto aperto viene coperto quando l'app non è attiva, così l'anteprima nel multitasking non lo mostra.
- **Ricerca nel testo (OCR):** esiste solo dentro il lettore, quindi è già dietro il gate.

## Test

- `ProtectedComicsTests`:
  - persistenza;
  - `id` assegnato;
  - gemelli protetti insieme;
  - riblocco;
  - grazia di 7 giorni;
  - trasferimento tramite hint;
  - eliminazione;
  - filtro Protetti.
- `ParentalLockTests`:
  - codice senza blocco app;
  - riblocco con blocco app spento;
  - la rimozione del codice svuota i protetti;
  - lo sblocco dell'app non sblocca i protetti.
- Dedup, spostamento e conversione legacy: la protezione passa al vincitore e sopravvive a `recreate`.
- Copertine: bloccata non viene letta, sbloccata viene decodificata.
- UI test iOS `ProtectedComicsUITests` con l'impostazione predefinita di blocco automatico:
  1. proteggi;
  2. gate;
  3. sblocca;
  4. Home;
  5. riapri;
  6. gate di nuovo.

Da verificare a mano:
1. Mac con più finestre: uno sblocco vale per tutte, con una sola richiesta Touch ID. Le finestre ripristinate al lancio mostrano il gate.
2. iPhone: l'anteprima nel multitasking di un fumetto protetto aperto è coperta.
3. Due dispositivi con lo stesso fumetto duplicato: dopo la dedup fatta dall'altro dispositivo, qui resta protetto.

Nota per i test: `--uitesting-reset` rimuove il codice (e ora anche i fumetti protetti) senza la protezione sandbox che ha `UITestReset` su macOS. Gli UI test del Mac non devono passarlo.
