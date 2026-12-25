import Foundation
import ImageIO

enum ComicReadError: LocalizedError {
    case unsupportedFormat
    case corruptArchive
    case pageOutOfRange
    case notDownloaded
    case downloadCancelled
    case notAvailableOnThisDevice
    case protectedByDRM
    case textBookNeedsPro
    case textBookNotOnTV
    case passwordRequired

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return AppLocalization.localizedString("Formato di file non supportato.", comment: "Comic reading error")
        case .corruptArchive:
            return AppLocalization.localizedString("Impossibile leggere l'archivio: il file potrebbe essere danneggiato o protetto da password.", comment: "Comic reading error")
        case .pageOutOfRange:
            return AppLocalization.localizedString("Pagina non disponibile.", comment: "Comic reading error")
        case .notDownloaded:
            return AppLocalization.localizedString("Il fumetto non è ancora stato scaricato da iCloud. Controlla la connessione e riprova.", comment: "Comic reading error")
        case .downloadCancelled:
            return AppLocalization.localizedString("Download annullato.", comment: "Comic reading error")
        case .notAvailableOnThisDevice:
            return AppLocalization.localizedString("Non disponibile su questo Apple TV. Caricalo da \"Account\".", comment: "Comic reading error")
        case .protectedByDRM:
            return AppLocalization.localizedString("Questo libro è protetto da DRM: Chunky non può aprirlo.", comment: "Comic reading error")
        case .textBookNeedsPro:
            return AppLocalization.localizedString("Per leggere i libri di testo serve Chunky Pro.", comment: "Comic reading error")
        case .textBookNotOnTV:
            return AppLocalization.localizedString("I libri di testo non si possono leggere su Apple TV.", comment: "Comic reading error")
        case .passwordRequired:
            return AppLocalization.localizedString("Questo PDF è protetto da password.", comment: "Comic reading error")
        }
    }
}

/// Provides access to a comic's pages, independent of the source format.
protocol ComicPageProvider {
    var pageCount: Int { get }
    func image(atPage index: Int) throws -> PlatformImage

    /// The page as a cover source, for formats without `rawData`: they may render it directly at
    /// about `maxDimension` pixels instead of at reading size.
    func coverImage(atPage index: Int, maxDimension: CGFloat) throws -> PlatformImage

    /// Raw bytes of the page (e.g. the JPEG/PNG inside the archive), when available.
    /// Lets thumbnails be generated without having to re-encode an already-decoded image.
    func rawData(atPage index: Int) throws -> Data?

    /// The page's proportions, read without decoding it; `nil` when they can't be known.
    func pagePixelSize(atPage index: Int) throws -> CGSize?

    /// Contents of ComicInfo.xml if present in the archive, used to populate series/title/number.
    var comicInfoXML: Data? { get }

    /// Already-digital text lines present in the file, if the format has any (the text layer of
    /// a PDF). `nil` means "this page has no extractable text, OCR is needed": that's the case
    /// for all CBZ/CBR files, which are images, and also for PDFs made up of scans only.
    func textLines(atPage index: Int) throws -> [RecognizedTextLine]?
}

extension ComicPageProvider {
    func coverImage(atPage index: Int, maxDimension: CGFloat) throws -> PlatformImage {
        try image(atPage: index)
    }
    func rawData(atPage index: Int) throws -> Data? { nil }
    /// From the image header. EXIF orientations 5-8 lie on their side.
    func pagePixelSize(atPage index: Int) throws -> CGSize? {
        guard let data = try rawData(atPage: index),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
    var comicInfoXML: Data? { nil }
    func textLines(atPage index: Int) throws -> [RecognizedTextLine]? { nil }
}

enum ComicPageProviderFactory {
    static func makeProvider(for url: URL, format: ComicFormat) throws -> ComicPageProvider {
        switch format {
        case .cbz:
            return try CBZPageProvider(fileURL: url)
        case .pdf:
            #if os(tvOS)
            // PDFKit doesn't exist on tvOS devices (only appears to resolve on the Simulator SDK).
            return try CGPDFPageProvider(fileURL: url)
            #else
            return try PDFPageProvider(fileURL: url)
            #endif
        case .cbr:
            return try CBRPageProvider(fileURL: url)
        case .cbt:
            return try TARPageProvider(fileURL: GzipTARPageProvider.isGzip(url) ? GzipTARPageProvider.decompressedTAR(for: url) : url)
        case .epub:
            return try EPUBPageProvider(fileURL: url)
        case .cb7:
            return try SevenZipPageProvider(fileURL: url)
        }
    }
}
