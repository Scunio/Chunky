import CoreData
import SwiftUI

#if !os(tvOS)
/// Settings → "Libreria e sincronizzazione": where new comics are saved (iCloud Drive or only this
/// device) and moving the existing ones between the two. tvOS has no iCloud Drive: always local.
struct LibraryLocationSection: View {
    @EnvironmentObject private var viewModel: LibraryViewModel

    var body: some View {
        LibraryLocationContent(viewModel: viewModel, move: viewModel.locationMove)
    }
}

private struct LibraryLocationContent: View {
    let viewModel: LibraryViewModel
    @ObservedObject var move: LibraryLocationMoveState
    @Environment(\.managedObjectContext) private var context
    @AppStorage(LibraryStorage.locationPreferenceKey) private var locationRawValue = LibraryStorage.Location.iCloud.rawValue

    /// nil until resolved off the main thread (it may wait on the ubiquity daemon).
    @State private var isICloudAvailable: Bool?
    @State private var sharedCount = 0
    @State private var deviceCount = 0
    @State private var isPlanning = false
    @State private var confirmation: LibraryViewModel.LocationMovePlan?
    @State private var lackingSpace: LibraryViewModel.LocationMovePlan?
    /// Offered right after switching the preference, when comics are left on the other side.
    @State private var offeredMove: LibraryViewModel.LocationMoveDirection?

    private var location: LibraryStorage.Location {
        LibraryStorage.Location(rawValue: locationRawValue) ?? .iCloud
    }

    private var locationBinding: Binding<LibraryStorage.Location> {
        Binding(
            get: { location },
            set: { newValue in
                guard newValue != location else { return }
                locationRawValue = newValue.rawValue
                if newValue == .device, sharedCount > 0 {
                    offeredMove = .toDevice
                } else if newValue == .iCloud, deviceCount > 0 {
                    offeredMove = .toICloud
                }
            }
        )
    }

    var body: some View {
        Section(header: Text("Posizione dei fumetti"), footer: footer) {
            if isICloudAvailable == false {
                Label("iCloud Drive non è disponibile: i fumetti vengono salvati su questo dispositivo.", systemImage: "internaldrive")
                    .foregroundColor(.secondary)
            } else {
                Picker("Salva i nuovi fumetti", selection: locationBinding) {
                    Text("iCloud Drive").tag(LibraryStorage.Location.iCloud)
                    Text("Su questo dispositivo").tag(LibraryStorage.Location.device)
                }
                .disabled(isICloudAvailable == nil)
            }

            if move.isRunning {
                moveProgress
            } else if isICloudAvailable == true {
                if sharedCount > 0 {
                    Button(AppLocalization.plural(
                        sharedCount,
                        singularKey: "Sposta %d fumetto su questo dispositivo…",
                        pluralKey: "Sposta %d fumetti su questo dispositivo…",
                        comment: "Settings button: move iCloud comics to the device"
                    )) {
                        plan(.toDevice)
                    }
                    .disabled(isPlanning)
                }
                if deviceCount > 0 {
                    Button(AppLocalization.plural(
                        deviceCount,
                        singularKey: "Sposta %d fumetto su iCloud Drive…",
                        pluralKey: "Sposta %d fumetti su iCloud Drive…",
                        comment: "Settings button: move device comics to iCloud Drive"
                    )) {
                        plan(.toICloud)
                    }
                    .disabled(isPlanning)
                }
            }

            if !move.isRunning, let result = move.lastResult {
                Text(summary(of: result))
                    .font(.footnote)
                    .foregroundColor(result.failed > 0 || result.stoppedForSpace ? .orange : .secondary)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: move.lastResult) { _, _ in refresh() }
        .alert(
            confirmationTitle,
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            presenting: confirmation
        ) { plan in
            Button("Sposta", role: plan.direction == .toDevice ? .destructive : nil) {
                viewModel.moveLibrary(plan.direction, context: context)
            }
            Button("Annulla", role: .cancel) {}
        } message: { plan in
            Text(confirmationMessage(for: plan))
        }
        .alert(
            "Spazio insufficiente",
            isPresented: Binding(get: { lackingSpace != nil }, set: { if !$0 { lackingSpace = nil } }),
            presenting: lackingSpace
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { plan in
            Text(AppLocalization.format(
                "Per spostare questi fumetti servono %@ liberi su questo dispositivo, ne restano %@.",
                comment: "Not enough space to move the library to the device",
                arguments: [
                    Self.bytes(plan.bytesToDownload + LibraryViewModel.LocationMovePlan.spaceMargin) as NSString,
                    Self.bytes(plan.availableBytes ?? 0) as NSString
                ]
            ))
        }
        .alert(
            offeredMove == .toDevice
                ? "Spostare anche i fumetti già in iCloud Drive?"
                : "Spostare anche i fumetti di questo dispositivo su iCloud Drive?",
            isPresented: Binding(get: { offeredMove != nil }, set: { if !$0 { offeredMove = nil } }),
            presenting: offeredMove
        ) { direction in
            Button("Sposta adesso") { plan(direction) }
            Button("Più tardi", role: .cancel) {}
        } message: { direction in
            Text(direction == .toDevice
                ? "Da ora i nuovi fumetti restano su questo dispositivo. Quelli già in iCloud Drive puoi spostarli adesso o in qualsiasi momento da qui."
                : "Da ora i nuovi fumetti vanno in iCloud Drive. Quelli salvati su questo dispositivo puoi spostarli adesso o in qualsiasi momento da qui.")
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private var moveProgress: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(move.direction == .toDevice ? "Sposto i fumetti su questo dispositivo…" : "Sposto i fumetti su iCloud Drive…")
            if move.total > 0 {
                ProgressView(value: Double(move.completed), total: Double(move.total))
                Text(AppLocalization.format(
                    "%@ di %@",
                    comment: "Library move progress: done of total",
                    arguments: [NSNumber(value: move.completed), NSNumber(value: move.total)]
                ))
                .font(.footnote)
                .foregroundColor(.secondary)
            } else {
                ProgressView()
            }
        }
        Button("Interrompi", role: .destructive) {
            viewModel.cancelLocationMove()
        }
    }

    private var footer: Text {
        let noBackup: String
        #if os(iOS)
        noBackup = " " + AppLocalization.localizedString(
            "Non sono inclusi nel backup iCloud: se elimini l'app o perdi il dispositivo, vanno persi.",
            comment: "Settings footer: device comics have no backup"
        )
        #else
        noBackup = ""
        #endif
        if isICloudAvailable == false || location == .device {
            return Text(AppLocalization.localizedString(
                "I fumetti salvati su questo dispositivo non usano spazio iCloud e non compaiono sugli altri tuoi dispositivi.",
                comment: "Settings footer: device library"
            ) + noBackup)
        }
        return Text("I fumetti in iCloud Drive compaiono su tutti i tuoi dispositivi e occupano spazio iCloud. Se lo spazio non basta, puoi tenerli solo su questo dispositivo.")
    }

    private var confirmationTitle: LocalizedStringKey {
        confirmation?.direction == .toICloud ? "Spostare su iCloud Drive?" : "Spostare su questo dispositivo?"
    }

    private func confirmationMessage(for plan: LibraryViewModel.LocationMovePlan) -> String {
        let count = AppLocalization.plural(plan.comicCount, singularKey: "%d fumetto", pluralKey: "%d fumetti", comment: "Number of comics to move")
        var parts = [AppLocalization.format(
            "Da spostare: %@ (%@).",
            comment: "Library move confirmation: count and size",
            arguments: [count as NSString, Self.bytes(plan.totalBytes) as NSString]
        )]
        switch plan.direction {
        case .toDevice:
            if plan.bytesToDownload > 0 {
                parts.append(AppLocalization.format(
                    "Prima vanno scaricati da iCloud %@ (spazio libero: %@).",
                    comment: "Library move confirmation: download size and free space",
                    arguments: [Self.bytes(plan.bytesToDownload) as NSString, Self.bytes(plan.availableBytes ?? 0) as NSString]
                ))
            }
            parts.append(AppLocalization.localizedString(
                "Usciranno da iCloud Drive, liberando spazio iCloud, e spariranno dagli altri tuoi dispositivi.",
                comment: "Library move confirmation: consequences of moving to the device"
            ))
        case .toICloud:
            parts.append(AppLocalization.localizedString(
                "Occuperanno spazio iCloud e compariranno anche sugli altri tuoi dispositivi.",
                comment: "Library move confirmation: consequences of moving to iCloud"
            ))
        }
        parts.append(AppLocalization.localizedString(
            "Puoi continuare a usare Chunky mentre li sposto.",
            comment: "Library move confirmation: runs in background"
        ))
        return parts.joined(separator: " ")
    }

    private func summary(of result: LibraryViewModel.LocationMoveResult) -> String {
        var parts = [AppLocalization.plural(
            result.moved,
            singularKey: "Spostato %d fumetto.",
            pluralKey: "Spostati %d fumetti.",
            comment: "Library move result"
        )]
        if result.failed > 0 {
            parts.append(AppLocalization.format(
                "Non riusciti: %@ (dettagli in Diagnostica).",
                comment: "Library move result: failures",
                arguments: [NSNumber(value: result.failed)]
            ))
        }
        if result.stoppedForSpace {
            parts.append(AppLocalization.localizedString("Interrotto: spazio esaurito.", comment: "Library move result: out of space"))
        } else if result.cancelled {
            parts.append(AppLocalization.localizedString("Interrotto.", comment: "Library move result: cancelled"))
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Actions

    private func plan(_ direction: LibraryViewModel.LocationMoveDirection) {
        isPlanning = true
        viewModel.planLocationMove(direction, context: context) { plan in
            isPlanning = false
            guard let plan, plan.comicCount > 0 else { return }
            if direction == .toDevice, !plan.hasEnoughSpace {
                lackingSpace = plan
            } else {
                confirmation = plan
            }
        }
    }

    private func refresh() {
        func count(_ predicate: NSPredicate) -> Int {
            let request = ComicEntity.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "sourceAccountID == nil AND isRemotePlaceholder == NO"),
                predicate
            ])
            return (try? context.count(for: request)) ?? 0
        }
        sharedCount = count(ComicEntity.notStoredOnDevicePredicate)
        deviceCount = count(ComicEntity.storedOnDevicePredicate)
        Task.detached(priority: .userInitiated) {
            let available = LibraryStorage.sharedRootIsCloud
            await MainActor.run { isICloudAvailable = available }
        }
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
#endif
