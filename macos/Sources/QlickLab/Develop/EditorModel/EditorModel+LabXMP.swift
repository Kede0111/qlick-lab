// Qlick Lab — GPL-3.0-only.
import Foundation

extension EditorModel {
    /// What an export of a photograph developed with `state` says of itself (`LabXMP`): the film and paper by their
    /// names (a film scanned has no paper), `recipe`, and the stars and words of its library `summary`.
    func labXMP(state: EditState, summary: LibrarySummary?, recipe: String?, photo: URL?, metadata: ExportMetadata) -> LabXMP {
        let names = developmentNames(state, photo: photo)
        return LabXMP(film: names.film, paper: names.paper, recipe: state.isScan ? nil : recipe,
                      rating: summary.flatMap(ExportRating.value), keywords: summary?.words.keywords ?? [],
                      title: summary?.words.title ?? "", caption: summary?.words.caption ?? "", photo: photo,
                      personal: metadata != .none)
    }

    /// The film and the paper a photograph developed with `state` names. A lab's scan was made on the film of its
    /// folder's card, if it says one, and on no paper here.
    func developmentNames(_ state: EditState, photo: URL?) -> (film: String?, paper: String?) {
        if state.isScan {
            let loaded = photo.map { lab.record(for: $0).filmLoaded } ?? ""
            return (loaded.isEmpty ? nil : loaded, nil)
        }
        return (filmName(state.film), state.params["io.scan_film"].bool ? nil : paperName(state.paper))
    }

    /// The open photograph's, with the recipe applied to it last.
    func currentLabXMP(_ save: SaveSettings) -> LabXMP {
        let recipe = appliedPreset.flatMap { url in presets.first { $0.url == url }?.name }
        return labXMP(state: state, summary: currentSummary, recipe: recipe, photo: source, metadata: save.metadata)
    }
}
