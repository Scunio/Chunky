import Foundation

/// What the purchase screen shows below the benefits.
enum ProViewState: Equatable {
    enum Notice: Equatable {
        /// Ask to Buy: someone has to approve.
        case pendingApproval
        case cancelled
        case failed
        case nothingToRestore
    }

    case loading
    case unavailable
    case offer(price: String, familyShareable: Bool, notice: Notice?)
    case alreadyPro
    /// Had Chunky before Pro went on sale.
    case included

    static func make(status: ProStatus, offer: ProOfferPhase, notice: Notice?) -> ProViewState {
        switch status {
        // Owning it wins over anything the product request says.
        case .purchased, .notOnSale: return .alreadyPro
        case .earlyUser: return .included
        case .free, .undetermined: break
        }
        switch offer {
        case .loading: return .loading
        case .unavailable: return .unavailable
        case .ready(let offer):
            return .offer(price: offer.displayPrice, familyShareable: offer.isFamilyShareable, notice: notice)
        }
    }
}
