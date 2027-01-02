import SwiftUI
import UIKit

/// Vista marcadora UIKit para el área de las 3 rayitas (44×56 pt) en cada fila próxima.
/// `PopupInteractionGestureCoordinator` consulta este tipo en hit-test para impedir que
/// LNPopupController robe el gesto de arrastre.
final class QueueDragHandleView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct QueueUpcomingItem: Equatable {
    let uuid: UUID
    let queueIndex: Int
    let track: PlayableTrack

    static func == (lhs: QueueUpcomingItem, rhs: QueueUpcomingItem) -> Bool {
        lhs.uuid == rhs.uuid &&
        lhs.queueIndex == rhs.queueIndex &&
        lhs.track.id == rhs.track.id &&
        lhs.track.title == rhs.track.title &&
        lhs.track.artist == rhs.track.artist
    }
}

// MARK: - Fade por elemento

/// Zona visible de una fila o header, en sus propias coordenadas.
struct QueueRowFadeState: Equatable {
    var clipTop: CGFloat?
    var topFade: CGFloat = 0
    var bottomEdge: CGFloat?
    var bottomFade: CGFloat = 50
    // Zona tapada por la fila que se arrastra
    var holeTop: CGFloat?
    var holeBottom: CGFloat?

    func alpha(at y: CGFloat) -> CGFloat {
        if let holeTop, let holeBottom, y >= holeTop, y < holeBottom { return 0 }
        var alpha: CGFloat = 1
        if let clipTop {
            if y < clipTop { return 0 }
            if topFade > 0 { alpha *= min(1, (y - clipTop) / topFade) }
        }
        if let bottomEdge {
            alpha *= max(0, min(1, (bottomEdge - y) / bottomFade))
        }
        return alpha
    }
}

@MainActor
final class QueueRowFade: ObservableObject {
    @Published private(set) var state = QueueRowFadeState()

    func update(_ newState: QueueRowFadeState) {
        if state != newState { state = newState }
    }
}

private struct QueueRowFadeKey: EnvironmentKey {
    static let defaultValue: QueueRowFade? = nil
}

extension EnvironmentValues {
    var queueRowFade: QueueRowFade? {
        get { self[QueueRowFadeKey.self] }
        set { self[QueueRowFadeKey.self] = newValue }
    }
}

/// Difumina cada elemento por separado. Una `layer.mask` en la celda aísla su
/// contenido y mata plusLighter; por eso esto va ANTES del `blendMode`.
private struct QueueFadeMask: ViewModifier {
    @ObservedObject var fade: QueueRowFade
    // Margen para no recortar sombras ni halos
    private let bleed: CGFloat = 16

    func body(content: Content) -> some View {
        content.mask {
            GeometryReader { geo in
                gradient(for: geo.frame(in: .named("queueRow")))
            }
            .padding(-bleed)
        }
    }

    // `frame` es el del área ya ampliada con el margen
    private func gradient(for frame: CGRect) -> LinearGradient {
        let state = fade.state
        let height = max(1, frame.height)
        var points: [CGFloat] = [frame.minY, frame.maxY]
        if let clipTop = state.clipTop {
            points += [clipTop - 0.01, clipTop, clipTop + state.topFade]
        }
        if let bottomEdge = state.bottomEdge {
            points += [bottomEdge - state.bottomFade, bottomEdge]
        }
        if let holeTop = state.holeTop, let holeBottom = state.holeBottom {
            points += [holeTop - 0.01, holeTop, holeBottom - 0.01, holeBottom]
        }
        let stops = points
            .filter { $0 >= frame.minY && $0 <= frame.maxY }
            .sorted()
            .map { y in
                Gradient.Stop(
                    color: Color.black.opacity(Double(state.alpha(at: y))),
                    location: (y - frame.minY) / height
                )
            }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

private struct QueueFadeModifier: ViewModifier {
    @Environment(\.queueRowFade) private var fade

    func body(content: Content) -> some View {
        if let fade {
            content.modifier(QueueFadeMask(fade: fade))
        } else {
            content
        }
    }
}

extension View {
    func queueFade() -> some View { modifier(QueueFadeModifier()) }

    fileprivate func queueRow(_ fade: QueueRowFade) -> some View {
        coordinateSpace(name: "queueRow").environment(\.queueRowFade, fade)
    }
}

// MARK: - Encabezado de reproducción automática

@MainActor
final class QueueStickyState: ObservableObject {
    /// Cuánto sube "Seguir reproduciendo" empujado por el encabezado de autoplay
    @Published private(set) var push: CGFloat = 0
    /// El encabezado de autoplay ya quedó fijo bajo las pills
    @Published private(set) var stuck = false
    let titleFade = QueueRowFade()

    func update(push newPush: CGFloat, stuck newStuck: Bool) {
        if push != newPush { push = newPush }
        if stuck != newStuck { stuck = newStuck }
        titleFade.update(QueueRowFadeState(clipTop: newPush > 0.5 ? 0 : nil, topFade: 10))
    }
}

private struct QueueUpcomingHeader<Pills: View, Title: View, Autoplay: View>: View {
    let pills: Pills
    let title: Title
    let autoplay: Autoplay
    let hasSubtitle: Bool
    @ObservedObject var sticky: QueueStickyState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            pills
            ZStack(alignment: .topLeading) {
                title
                    .offset(y: -sticky.push)
                    .opacity(sticky.stuck ? 0 : 1)
                autoplay
                    .opacity(sticky.stuck ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: hasSubtitle ? 38 : 22, alignment: .top)
            .coordinateSpace(name: "queueRow")
            .environment(\.queueRowFade, sticky.titleFade)
        }
        .padding(.top, 2)
        .padding(.bottom, hasSubtitle ? 8 : 4)
        // Si por un instante le dan menos alto, el contenido no debe subirse
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct QueueAutoplayTitle: View {
    let title: String
    let subtitle: String
    let titleOpacity: Double
    let artistOpacity: Double
    let textBlend: BlendMode

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: "infinity")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(titleOpacity))
                    .queueFade()
                    .blendMode(textBlend)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(titleOpacity))
                    .queueFade()
                    .blendMode(textBlend)
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(artistOpacity))
                .queueFade()
                .vibrantSecondary(textBlend)
                .lineLimit(1)
        }
        .padding(.horizontal, 26)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct QueueCollectionView<MiniHeader: View, PillsRow: View, PlayingNextHeader: View>: UIViewRepresentable {
    let currentTrack: PlayableTrack
    let historyItems: [PlayableTrack]
    let upcomingItems: [QueueUpcomingItem]
    let currentIndex: Int
    let coverSettled: Bool
    var hasPlayingNextSubtitle: Bool = false
    /// Fila de `upcomingItems` donde empieza la reproducción automática
    let autoplayStartRow: Int?
    let totalQueueCount: Int
    let isPlaying: Bool
    let titleOpacity: Double
    let artistOpacity: Double
    let textBlend: BlendMode
    let iconsBlend: BlendMode
    let isFavorite: (String) -> Bool
    let isNotRecommended: (String) -> Bool
    let localize: (String, String, String) -> String

    @ViewBuilder let miniHeaderContent: () -> MiniHeader
    @ViewBuilder let pillsRowContent: () -> PillsRow
    @ViewBuilder let playingNextHeaderContent: () -> PlayingNextHeader

    let onTapHistory: (PlayableTrack) -> Void
    let onClearHistory: () -> Void
    let onTapUpcoming: (Int) -> Void
    let onMoveUpcoming: (Int, Int) -> Void
    let onRemoveUpcoming: (Int) -> Void
    let onToggleFavorite: (PlayableTrack) -> Void
    let onDownload: (PlayableTrack) -> Void
    let onToggleNotRecommended: (PlayableTrack) -> Void
    let onReorderingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> QueueFadeContainerView {
        let container = QueueFadeContainerView()
        let collectionView = QueueManagedCollectionView(
            frame: .zero,
            collectionViewLayout: context.coordinator.makeLayout()
        )
        collectionView.backgroundColor = .clear
        collectionView.showsVerticalScrollIndicator = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.clipsToBounds = false
        collectionView.delegate = context.coordinator

        collectionView.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.handleCollectionLayout()
        }

        collectionView.onDetach = { [weak coordinator = context.coordinator] in
            coordinator?.resetInitialOffset()
        }

        container.embed(collectionView)
        context.coordinator.attach(collectionView: collectionView)
        context.coordinator.applySnapshot(animated: false, forceInitialOffset: true)
        return container
    }

    func updateUIView(_ uiView: QueueFadeContainerView, context: Context) {
        let coordinator = context.coordinator
        let previousTrackID = coordinator.lastTrackID
        let trackChanged = previousTrackID != nil && previousTrackID != currentTrack.id

        coordinator.parent = self
        coordinator.lastTrackID = currentTrack.id

        if trackChanged {
            if coordinator.isReordering {
                coordinator.cancelActiveReorder()
            }
            coordinator.applySnapshot(animated: true, forceInitialOffset: false)
            coordinator.reconfigureVisibleHeaders()
            DispatchQueue.main.async {
                coordinator.scrollToCurrentAnchor(animated: true)
            }
            return
        }

        if coordinator.isReordering {
            coordinator.hasPendingSnapshot = true
            return
        }

        coordinator.applySnapshot(animated: true, forceInitialOffset: false)
        coordinator.reconfigureVisibleHeaders()
    }

    // MARK: - Container & Managed Collection View

    /// Sin máscara a propósito: una máscara aquí aísla todo el contenido, así que
    /// plusLighter (vibrancy) y el blur dejan de mezclarse con el fondo.
    /// Los fades los hace cada elemento con `queueFade()`.
    final class QueueFadeContainerView: UIView {
        private(set) var collectionView: UICollectionView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            clipsToBounds = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func embed(_ cv: UICollectionView) {
            self.collectionView = cv
            cv.translatesAutoresizingMaskIntoConstraints = false
            addSubview(cv)
            NSLayoutConstraint.activate([
                cv.topAnchor.constraint(equalTo: topAnchor),
                cv.leadingAnchor.constraint(equalTo: leadingAnchor),
                cv.trailingAnchor.constraint(equalTo: trailingAnchor),
                cv.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }

    private final class QueueManagedCollectionView: UICollectionView {
        var onLayout: (() -> Void)?
        var onDetach: (() -> Void)?

        // En el tope, jalar hacia abajo no rebota la lista: el gesto pasa al reproductor para cerrarlo
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === panGestureRecognizer,
               contentOffset.y <= -adjustedContentInset.top + 2.0 {
                let v = panGestureRecognizer.velocity(in: self)
                if v.y > 0 && abs(v.x) <= v.y * 1.25 {
                    return false
                }
            }
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                onDetach?()
            } else {
                setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }

    // MARK: - Cell with Drag Highlight & Trailing Handle Marker

    private final class QueueItemCell: UICollectionViewListCell {
        let dragHandleMarker = QueueDragHandleView()
        let fade = QueueRowFade()
        var isAutoplayHeader = false
        // Barra de arrastre: velo claro sobre el fondo, sin blur (se ve gris) ni líneas
        private let highlightView = UIView()
        private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        private let shadowView = UIView()
        private var configuredAsUpcoming = false
        private var isDragHighlighted = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            clipsToBounds = false

            automaticallyUpdatesBackgroundConfiguration = false
            highlightView.isHidden = true
            highlightView.alpha = 0
            highlightView.isUserInteractionEnabled = false
            highlightView.backgroundColor = .clear

            blurView.isUserInteractionEnabled = false
            blurView.layer.cornerRadius = 0
            blurView.clipsToBounds = true
            blurView.contentView.backgroundColor = UIColor.white.withAlphaComponent(0.05)

            shadowView.isUserInteractionEnabled = false
            shadowView.layer.shadowColor = UIColor.black.cgColor
            shadowView.layer.shadowOffset = CGSize(width: 0, height: 6)
            shadowView.layer.shadowRadius = 14
            shadowView.layer.shadowOpacity = 0.34
            highlightView.addSubview(shadowView)
            highlightView.addSubview(blurView)

            // Van en la celda y no en contentView: UIKit reemplaza contentView
            // al asignar contentConfiguration.
            addSubview(highlightView)
            addSubview(dragHandleMarker)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func setUpcomingHandleEnabled(_ enabled: Bool) {
            configuredAsUpcoming = enabled
            dragHandleMarker.isHidden = !enabled
            setNeedsLayout()
        }

        func setDragHighlighted(_ highlighted: Bool, animated: Bool = true) {
            isDragHighlighted = highlighted
            if highlighted {
                highlightView.isHidden = false
                setNeedsLayout()
            }
            let apply = {
                self.highlightView.alpha = highlighted ? 1.0 : 0.0
            }
            let finish: (Bool) -> Void = { _ in
                if !self.isDragHighlighted {
                    self.highlightView.isHidden = true
                }
            }
            if animated {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: apply, completion: finish)
            } else {
                apply()
                finish(true)
            }
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            fade.update(QueueRowFadeState())
            isAutoplayHeader = false
            layer.zPosition = 0
            setDragHighlighted(false, animated: false)
            setUpcomingHandleEnabled(false)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            highlightView.frame = bounds
            blurView.frame = bounds
            shadowView.frame = bounds
            shadowView.layer.shadowPath = UIBezierPath(rect: bounds).cgPath
            sendSubviewToBack(highlightView)
            if configuredAsUpcoming {
                // Zona exacta 44×56 pt al borde derecho (con margen derecho 18 pt)
                let handleWidth: CGFloat = 44
                let trailingInset: CGFloat = 18
                dragHandleMarker.frame = CGRect(
                    x: max(0, bounds.width - trailingInset - handleWidth),
                    y: 0,
                    width: handleWidth + trailingInset,
                    height: bounds.height
                )
                bringSubviewToFront(dragHandleMarker)
            }
        }
    }

    private final class QueueTransparentHeaderView: UICollectionReusableView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            layer.zPosition = 10
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private var hostingController: UIHostingController<AnyView>?
        let fade = QueueRowFade()

        func configure<V: View>(with content: V) {
            let rootView = content.queueRow(fade)
            if let hc = hostingController {
                hc.rootView = AnyView(rootView)
            } else {
                let hc = UIHostingController(rootView: AnyView(rootView))
                hc.view.backgroundColor = .clear
                hc.view.translatesAutoresizingMaskIntoConstraints = false
                if #available(iOS 16.0, *) {
                    hc.sizingOptions = .intrinsicContentSize
                }
                if #available(iOS 16.4, *) {
                    hc.safeAreaRegions = []
                }
                addSubview(hc.view)
                NSLayoutConstraint.activate([
                    hc.view.topAnchor.constraint(equalTo: topAnchor),
                    hc.view.leadingAnchor.constraint(equalTo: leadingAnchor),
                    hc.view.trailingAnchor.constraint(equalTo: trailingAnchor),
                    hc.view.bottomAnchor.constraint(equalTo: bottomAnchor)
                ])
                hostingController = hc
            }
            layer.zPosition = 10
        }
    }

    // MARK: - Data Source Types

    enum Section: Int, CaseIterable {
        case history
        case current
        case upcoming
    }

    enum Item: Hashable {
        case history(id: String)
        case current(id: String)
        case upcoming(id: UUID)
        case autoplayHeader
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        var parent: QueueCollectionView
        var lastTrackID: String?

        private weak var collectionView: UICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>?
        private var reorderGesture: UILongPressGestureRecognizer?

        private var hasInitializedOffset = false
        private var isInitializingOffset = false
        private var dragStartOffsetY: CGFloat = 0
        private weak var draggingCell: QueueItemCell?
        private(set) var isReordering = false
        var hasPendingSnapshot = false
        private let sticky = QueueStickyState()

        private var draggingItem: Item?
        private var draggingIndexPath: IndexPath?
        private var dragStartX: CGFloat = 0
        private var lastDragTouchInCV: CGPoint = .zero
        private var lastProposedMoveIndexPath: IndexPath?

        nonisolated(unsafe) private var displayLink: CADisplayLink?
        private var historyLookup: [String: PlayableTrack] = [:]
        private var upcomingLookup: [UUID: QueueUpcomingItem] = [:]
        private var lastVisualSignature: String = ""

        // Haptics reutilizados y preparados (con histéresis de 8 pt)
        private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
        private let softGenerator = UIImpactFeedbackGenerator(style: .soft)
        private let selectionGenerator = UISelectionFeedbackGenerator()
        private var isInHistoryZone = false
        private var arePillsPinned = false
        private let hapticHysteresis: CGFloat = 8
        private static var fadeHeight: CGFloat { 50 }
        // 8 de padding + 56 de portada + 6 para la sombra
        private static var currentRowHeight: CGFloat { 70 }
        private static var currentBottomInset: CGFloat { 14 }

        init(parent: QueueCollectionView) {
            self.parent = parent
            self.lastTrackID = parent.currentTrack.id
            super.init()
            lightGenerator.prepare()
            softGenerator.prepare()
            selectionGenerator.prepare()
        }

        deinit {
            displayLink?.invalidate()
        }

        // MARK: Layout

        func makeLayout() -> UICollectionViewCompositionalLayout {
            let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
                guard let section = Section(rawValue: sectionIndex) else { return nil }
                let hasHistory = !(self?.parent.historyItems.isEmpty ?? true)

                switch section {
                case .history:
                    let itemSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .absolute(56)
                    )
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .absolute(56)
                    )
                    let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
                    let layoutSection = NSCollectionLayoutSection(group: group)
                    if hasHistory {
                        let headerSize = NSCollectionLayoutSize(
                            widthDimension: .fractionalWidth(1.0),
                            heightDimension: .absolute(44)
                        )
                        let header = NSCollectionLayoutBoundarySupplementaryItem(
                            layoutSize: headerSize,
                            elementKind: UICollectionView.elementKindSectionHeader,
                            alignment: .top
                        )
                        header.pinToVisibleBounds = true
                        header.zIndex = 10
                        layoutSection.boundarySupplementaryItems = [header]
                        layoutSection.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0)
                    }
                    return layoutSection

                case .current:
                    let itemSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .absolute(Self.currentRowHeight)
                    )
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .absolute(Self.currentRowHeight)
                    )
                    let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
                    let layoutSection = NSCollectionLayoutSection(group: group)
                    layoutSection.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: Self.currentBottomInset, trailing: 0)
                    return layoutSection

                case .upcoming:
                    // Lista nativa: UIKit pone el gesto de deslizar para eliminar
                    var list = UICollectionLayoutListConfiguration(appearance: .plain)
                    list.backgroundColor = .clear
                    list.showsSeparators = false
                    list.headerMode = .none // el header fijo se añade abajo
                    list.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                        self?.removeSwipeActions(at: indexPath)
                    }
                    let layoutSection = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
                    let titleH: CGFloat = (self?.parent.hasPlayingNextSubtitle == true) ? 38 : 22
                    let bottomPad: CGFloat = (self?.parent.hasPlayingNextSubtitle == true) ? 8 : 4
                    let headerSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .absolute(2 + 40 + 12 + titleH + bottomPad)
                    )
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: headerSize,
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    header.pinToVisibleBounds = true
                    header.zIndex = 10
                    layoutSection.boundarySupplementaryItems = [header]
                    layoutSection.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 0, bottom: 24, trailing: 0)
                    return layoutSection
                }
            }
            return layout
        }

        // MARK: Swipe to delete

        private func removeSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard !isReordering,
                  let item = dataSource?.itemIdentifier(for: indexPath),
                  case .upcoming(let uuid) = item else { return nil }

            let remove = UIContextualAction(style: .destructive, title: nil) { [weak self] _, _, completion in
                // El índice se lee al confirmar, por si la cola cambió con el gesto abierto
                guard let self, let entry = self.upcomingLookup[uuid] else {
                    completion(false)
                    return
                }
                self.lightGenerator.impactOccurred()
                self.parent.onRemoveUpcoming(entry.queueIndex)
                completion(true)
            }
            remove.image = UIImage(systemName: "minus.circle.fill")
            remove.accessibilityLabel = parent.localize("Eliminar de la cola", "Remove from Queue", "Remover da fila")

            let configuration = UISwipeActionsConfiguration(actions: [remove])
            configuration.performsFirstActionWithFullSwipe = true
            return configuration
        }

        // MARK: Attach & DataSource

        func attach(collectionView: UICollectionView) {
            self.collectionView = collectionView

            let cellRegistration = UICollectionView.CellRegistration<QueueItemCell, Item> { [weak self] cell, _, item in
                self?.configure(cell: cell, item: item)
            }

            let headerRegistration = UICollectionView.SupplementaryRegistration<QueueTransparentHeaderView>(
                elementKind: UICollectionView.elementKindSectionHeader
            ) { [weak self] headerView, _, indexPath in
                self?.configureHeader(headerView, indexPath: indexPath)
            }

            let ds = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { cv, indexPath, item in
                cv.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
            }

            ds.supplementaryViewProvider = { cv, kind, indexPath in
                guard kind == UICollectionView.elementKindSectionHeader else { return nil }
                return cv.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
            }

            ds.reorderingHandlers.canReorderItem = { item in
                if case .upcoming = item { return true }
                return false
            }

            ds.reorderingHandlers.didReorder = { [weak self] transaction in
                self?.handleDidReorder(transaction)
            }

            self.dataSource = ds

            // Gesto de reordenación inmediato (minimumPressDuration = 0) solo sobre las 3 rayitas
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleReorderGesture(_:)))
            longPress.minimumPressDuration = 0
            longPress.allowableMovement = .greatestFiniteMagnitude
            longPress.cancelsTouchesInView = true
            longPress.delaysTouchesBegan = false
            longPress.delegate = self
            collectionView.addGestureRecognizer(longPress)
            collectionView.panGestureRecognizer.require(toFail: longPress)
            self.reorderGesture = longPress
        }

        private func configure(cell: QueueItemCell, item: Item) {
            cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
            let fade = cell.fade
            let isDragged = (item == draggingItem)
            cell.isAutoplayHeader = (item == .autoplayHeader)
            cell.layer.zPosition = isDragged ? 200 : 0
            cell.setDragHighlighted(isDragged, animated: false)

            switch item {
            case .history(let trackID):
                cell.setUpcomingHandleEnabled(false)
                guard let track = historyLookup[trackID] else { return }
                let titleOpacity = parent.titleOpacity
                let artistOpacity = parent.artistOpacity
                let textBlend = parent.textBlend
                cell.contentConfiguration = UIHostingConfiguration {
                    HStack(spacing: 12) {
                        CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                            .frame(width: track.isMusicVideo ? 74 : 42, height: 42)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .queueFade()
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(track.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(titleOpacity))
                                    .queueFade()
                                    .blendMode(textBlend)
                                    .lineLimit(1)
                                if track.isExplicit == true {
                                    ExplicitBadge(useVibrancy: textBlend == .plusLighter)
                                }
                            }
                            Text(track.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(Color.white.opacity(artistOpacity))
                                .queueFade()
                                .vibrantSecondary(textBlend)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 26)
                    .frame(height: 56)
                    .queueRow(fade)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 56)

            case .autoplayHeader:
                cell.setUpcomingHandleEnabled(false)
                let title = autoplayTitle()
                cell.contentConfiguration = UIHostingConfiguration {
                    title
                        .padding(.top, 14)
                        .frame(height: 64, alignment: .top)
                        .queueRow(fade)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 64)

            case .current:
                cell.setUpcomingHandleEnabled(false)
                let miniHeader = parent.miniHeaderContent()
                cell.contentConfiguration = UIHostingConfiguration {
                    miniHeader
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: Self.currentRowHeight, alignment: .top)
                        .queueRow(fade)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: Self.currentRowHeight)

            case .upcoming(let uuid):
                cell.setUpcomingHandleEnabled(true)
                guard let entry = upcomingLookup[uuid] else { return }
                let track = entry.track
                let titleOpacity = parent.titleOpacity
                let artistOpacity = parent.artistOpacity
                let textBlend = parent.textBlend
                let iconsBlend = parent.iconsBlend
                cell.contentConfiguration = UIHostingConfiguration {
                    HStack(spacing: 4) {
                        HStack(spacing: 12) {
                            CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                                .frame(width: track.isMusicVideo ? 74 : 42, height: 42)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .queueFade()
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(track.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(titleOpacity))
                                        .queueFade()
                                        .blendMode(textBlend)
                                        .lineLimit(1)
                                    if track.isExplicit == true {
                                        ExplicitBadge(useVibrancy: textBlend == .plusLighter)
                                    }
                                }
                                Text(track.artist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.white.opacity(artistOpacity))
                                    .queueFade()
                                    .vibrantSecondary(textBlend)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        VStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { _ in
                                Capsule(style: .continuous)
                                    .frame(width: 20, height: 1.6)
                            }
                        }
                        .foregroundStyle(Color.white.opacity(isDragged ? 0.94 : artistOpacity))
                        .queueFade()
                        .vibrantSecondary(iconsBlend)
                        .frame(width: 44, height: 56)
                    }
                    .padding(.leading, 26)
                    .padding(.trailing, 18)
                    .frame(height: 56)
                    .queueRow(fade)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 56)
            }
        }

        private func autoplayTitle() -> QueueAutoplayTitle {
            QueueAutoplayTitle(
                title: parent.localize("Reproducción automática", "Autoplay", "Reprodução automática"),
                subtitle: parent.localize("Se seguirá reproduciendo música similar", "Similar music will keep playing", "Músicas parecidas continuarão tocando"),
                titleOpacity: parent.titleOpacity,
                artistOpacity: parent.artistOpacity,
                textBlend: parent.textBlend
            )
        }

        private func configureHeader(_ headerView: QueueTransparentHeaderView, indexPath: IndexPath) {
            guard let section = Section(rawValue: indexPath.section) else { return }
            switch section {
            case .history:
                let titleText = parent.localize("Historial", "History", "Histórico")
                let clearText = parent.localize("Borrar", "Clear", "Limpar")
                let titleOpacity = parent.titleOpacity
                let artistOpacity = parent.artistOpacity
                let textBlend = parent.textBlend
                headerView.configure(with:
                    HStack {
                        Text(titleText)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Color.white.opacity(titleOpacity))
                            .queueFade()
                            .blendMode(textBlend)
                        Spacer()
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            self.parent.onClearHistory()
                            self.scrollToCurrentAnchor(animated: true)
                        } label: {
                            Text(clearText)
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(artistOpacity))
                                .queueFade()
                                .vibrantSecondary(textBlend)
                        }
                        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                    }
                    .padding(.horizontal, 26)
                    .frame(height: 44)
                )

            case .current:
                headerView.configure(with: EmptyView())

            case .upcoming:
                let pills = parent.pillsRowContent()
                let playingNext = parent.playingNextHeaderContent()
                headerView.configure(with:
                    QueueUpcomingHeader(pills: pills, title: playingNext, autoplay: autoplayTitle(), hasSubtitle: parent.hasPlayingNextSubtitle, sticky: sticky)
                )
            }
        }

        // MARK: Snapshot

        func applySnapshot(animated: Bool, forceInitialOffset: Bool) {
            guard let dataSource else { return }

            let oldHistory = historyLookup
            let oldUpcoming = upcomingLookup
            let newHistory = Dictionary(uniqueKeysWithValues: parent.historyItems.map { ($0.id, $0) })
            let newUpcoming = Dictionary(uniqueKeysWithValues: parent.upcomingItems.map { ($0.uuid, $0) })
            let newVisualSig = "\(parent.currentTrack.id)|\(parent.titleOpacity)|\(parent.artistOpacity)|\(parent.textBlend)|\(parent.iconsBlend)|\(parent.isPlaying)|\(parent.coverSettled)|\(parent.hasPlayingNextSubtitle)"
            let visualChanged = (newVisualSig != lastVisualSignature)

            historyLookup = newHistory
            upcomingLookup = newUpcoming
            lastVisualSignature = newVisualSig

            let previousSnapshot = dataSource.snapshot()
            let previousItems = previousSnapshot.itemIdentifiers
            let existingIDs = Set(previousItems)

            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            snapshot.appendSections([.history, .current, .upcoming])

            if !parent.historyItems.isEmpty {
                snapshot.appendItems(parent.historyItems.map { .history(id: $0.id) }, toSection: .history)
            }

            snapshot.appendItems([.current(id: parent.currentTrack.id)], toSection: .current)
            var upcoming = parent.upcomingItems.map { Item.upcoming(id: $0.uuid) }
            if let row = parent.autoplayStartRow {
                upcoming.insert(.autoplayHeader, at: max(0, min(row, upcoming.count)))
            }
            snapshot.appendItems(upcoming, toSection: .upcoming)

            let newItems = snapshot.itemIdentifiers
            let structureChanged = (previousItems != newItems)

            // Reconfigura únicamente los items cuyos datos o estilo visual cambiaron
            var toReconfigure: [Item] = []
            for item in newItems where existingIDs.contains(item) {
                switch item {
                case .history(let id):
                    guard let n = newHistory[id] else { continue }
                    let o = oldHistory[id]
                    if visualChanged || o?.title != n.title || o?.artist != n.artist || o?.isExplicit != n.isExplicit || o?.thumbURL != n.thumbURL || o?.coverURL != n.coverURL {
                        toReconfigure.append(item)
                    }
                case .current, .autoplayHeader:
                    if visualChanged {
                        toReconfigure.append(item)
                    }
                case .upcoming(let uuid):
                    guard let n = newUpcoming[uuid] else { continue }
                    let o = oldUpcoming[uuid]
                    if visualChanged || o != n || o?.track.isExplicit != n.track.isExplicit || o?.track.thumbURL != n.track.thumbURL || o?.track.coverURL != n.track.coverURL {
                        toReconfigure.append(item)
                    }
                }
            }

            if !structureChanged && toReconfigure.isEmpty && !forceInitialOffset {
                return
            }

            if !toReconfigure.isEmpty {
                snapshot.reconfigureItems(toReconfigure)
            }

            // Si el historial cambia estando en el ancla, hay que volver a anclar
            var shouldReanchor = false
            if hasInitializedOffset, let cv = collectionView, oldHistory.count != newHistory.count {
                shouldReanchor = abs(cv.contentOffset.y - currentAnchorY()) < 2
            }

            dataSource.apply(snapshot, animatingDifferences: animated && structureChanged) { [weak self] in
                guard let self else { return }
                self.updateBottomInset()
                self.applyHeaderClipMasks()
                if !self.hasInitializedOffset {
                    self.initializeOffsetIfNeeded()
                } else if shouldReanchor {
                    self.scrollToCurrentAnchor(animated: false)
                }
            }
        }

        // MARK: Offsets & Snap (historial abierto / portada / pills fijadas)

        func handleCollectionLayout() {
            updateBottomInset()
            initializeOffsetIfNeeded()
            applyHeaderClipMasks()
        }

        func resetInitialOffset() {
            hasInitializedOffset = false
        }

        private func initializeOffsetIfNeeded() {
            guard !hasInitializedOffset, !isInitializingOffset,
                  let cv = collectionView,
                  cv.bounds.width > 10, cv.bounds.height > 10,
                  (dataSource?.snapshot().numberOfItems ?? 0) > 0 else { return }
            isInitializingOffset = true
            defer { isInitializingOffset = false }

            cv.layoutIfNeeded()
            updateBottomInset()

            let ip = IndexPath(item: 0, section: Section.current.rawValue)
            guard cv.layoutAttributesForItem(at: ip) != nil else { return }
            let y = currentAnchorY()
            // Con historial, y == 0 significa que su altura todavía no está calculada
            guard parent.historyItems.isEmpty || y > 0 else { return }

            cv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            hasInitializedOffset = true
        }

        private func currentAnchorY() -> CGFloat {
            guard let cv = collectionView else { return 0 }
            let ip = IndexPath(item: 0, section: Section.current.rawValue)
            if let attrs = cv.layoutAttributesForItem(at: ip) {
                return max(-cv.adjustedContentInset.top, attrs.frame.minY - cv.adjustedContentInset.top)
            }
            return -cv.adjustedContentInset.top
        }

        private func historyStopY() -> CGFloat {
            guard let cv = collectionView, !parent.historyItems.isEmpty else {
                return currentAnchorY()
            }
            return max(-cv.adjustedContentInset.top, currentAnchorY() - 44)
        }

        /// Offset donde las pills quedan fijadas arriba. Se calcula desde la celda actual
        /// porque los atributos de un header fijado cambian con el scroll.
        private func pillsPinOffsetY() -> CGFloat {
            guard let cv = collectionView else { return currentAnchorY() }
            let ip = IndexPath(item: 0, section: Section.current.rawValue)
            guard let attrs = cv.layoutAttributesForItem(at: ip) else {
                return currentAnchorY() + Self.currentRowHeight + Self.currentBottomInset
            }
            return max(currentAnchorY(), attrs.frame.maxY + Self.currentBottomInset - cv.adjustedContentInset.top)
        }

        private func updateBottomInset() {
            guard let cv = collectionView, cv.bounds.height > 10 else { return }
            // Siempre debe poder llegarse a las pills fijadas, aunque la cola sea corta
            let pinY = pillsPinOffsetY()
            let contentH = cv.collectionViewLayout.collectionViewContentSize.height
            let minNeeded = max(0, (pinY + cv.bounds.height) - contentH)
            if abs(cv.contentInset.bottom - minNeeded) > 1.0 {
                cv.contentInset.bottom = minNeeded
            }
        }

        func scrollToCurrentAnchor(animated: Bool) {
            guard let cv = collectionView else { return }
            cv.layoutIfNeeded()
            updateBottomInset()
            let targetY = currentAnchorY()
            cv.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            applyHeaderClipMasks()

            // Hápticos solo con scroll del usuario (dragging/decelerating), nunca programático
            guard scrollView.isDragging || scrollView.isDecelerating else { return }
            guard !isReordering else { return }

            let y = scrollView.contentOffset.y

            if !parent.historyItems.isEmpty {
                let hStop = historyStopY()
                if !isInHistoryZone && y <= hStop + 2 {
                    isInHistoryZone = true
                    softGenerator.impactOccurred(intensity: 0.62)
                    softGenerator.prepare()
                } else if isInHistoryZone && y > hStop + hapticHysteresis {
                    isInHistoryZone = false
                }
            } else {
                isInHistoryZone = false
            }

            let pStop = pillsPinOffsetY()
            if !arePillsPinned && y >= pStop - 2 {
                arePillsPinned = true
                softGenerator.impactOccurred(intensity: 0.52)
                softGenerator.prepare()
            } else if arePillsPinned && y < pStop - hapticHysteresis {
                arePillsPinned = false
            }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            dragStartOffsetY = scrollView.contentOffset.y
        }

        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            guard !isReordering else { return }
            let cY = currentAnchorY()
            let pinY = pillsPinOffsetY()
            let targetY = targetContentOffset.pointee.y
            var snapY: CGFloat?

            if targetY < cY - 0.5, !parent.historyItems.isEmpty {
                if dragStartOffsetY > cY + 1 {
                    // Un impulso desde la cola se detiene en la portada
                    snapY = cY
                } else {
                    let openY = max(-scrollView.adjustedContentInset.top, cY - scrollView.bounds.height)
                    // Más arriba de openY ya se está navegando el historial: scroll libre
                    if targetY > openY {
                        // 44 = header, 8 = inset inferior, 56 = fila (cuenta desde media fila)
                        let visibleRows = Int(((cY - targetY - 52) / 56).rounded())
                        let rowsToOpen = min(3, parent.historyItems.count)
                        snapY = visibleRows >= rowsToOpen ? openY : cY
                    }
                }
            } else if targetY > cY + 0.5 && targetY < pinY - 0.5 {
                // La portada nunca queda a medias
                if velocity.y > 0.2 {
                    snapY = pinY
                } else if velocity.y < -0.2 {
                    snapY = cY
                } else {
                    snapY = (targetY - cY) < (pinY - targetY) ? cY : pinY
                }
            }

            guard let snapY else { return }
            let currentY = scrollView.contentOffset.y
            if abs(velocity.y) > 0.2 && (snapY - currentY) * velocity.y > 0 {
                targetContentOffset.pointee.y = snapY
            } else {
                // Sin impulso (o en sentido contrario) se anima a mano para evitar saltos
                targetContentOffset.pointee = scrollView.contentOffset
                DispatchQueue.main.async { [weak scrollView] in
                    scrollView?.setContentOffset(CGPoint(x: 0, y: snapY), animated: true)
                }
            }
        }

        // MARK: Fades en el borde superior, bajo headers fijos y abajo

        func reconfigureVisibleHeaders() {
            guard let cv = collectionView else { return }
            let kind = UICollectionView.elementKindSectionHeader
            let indexPaths = cv.indexPathsForVisibleSupplementaryElements(ofKind: kind)
            for ip in indexPaths {
                guard let header = cv.supplementaryView(forElementKind: kind, at: ip) as? QueueTransparentHeaderView else {
                    continue
                }
                configureHeader(header, indexPath: ip)
            }
        }

        private func applyHeaderClipMasks() {
            guard let cv = collectionView else { return }

            var headerMaxYBySection: [Int: CGFloat] = [:]
            let kind = UICollectionView.elementKindSectionHeader
            let headerIndexPaths = cv.indexPathsForVisibleSupplementaryElements(ofKind: kind)
            for ip in headerIndexPaths {
                if let header = cv.supplementaryView(forElementKind: kind, at: ip) {
                    header.layer.zPosition = 10
                    headerMaxYBySection[ip.section] = header.frame.maxY
                }
            }

            let currentIP = IndexPath(item: 0, section: Section.current.rawValue)
            let currentMaxY = cv.layoutAttributesForItem(at: currentIP)?.frame.maxY ?? 0
            let offsetY = cv.contentOffset.y
            let topEdge = offsetY + cv.adjustedContentInset.top
            let bottomEdge = offsetY + cv.bounds.height
            // Cada fade superior crece con lo que ya pasó por el borde (0 en reposo)
            func ramp(_ travelled: CGFloat) -> CGFloat {
                min(Self.fadeHeight, max(0, travelled))
            }

            for ip in headerIndexPaths {
                guard let header = cv.supplementaryView(forElementKind: kind, at: ip) as? QueueTransparentHeaderView else { continue }
                // Solo se difumina arriba cuando la sección lo empuja fuera
                let pushed = topEdge - header.frame.minY
                header.fade.update(QueueRowFadeState(
                    clipTop: pushed > 0.5 ? pushed : nil,
                    topFade: ramp(pushed),
                    bottomEdge: bottomEdge - header.frame.minY,
                    bottomFade: Self.fadeHeight
                ))
            }

            // Empuje de "Seguir reproduciendo" y fijado del encabezado de autoplay
            var autoplayStuck = false
            var push: CGFloat = 0
            if let headerIP = headerIndexPaths.first(where: { $0.section == Section.upcoming.rawValue }),
               let header = cv.supplementaryView(forElementKind: kind, at: headerIP),
               let ip = dataSource?.indexPath(for: .autoplayHeader),
               let attrs = cv.layoutAttributesForItem(at: ip) {
                // 54 = 2 + pills 40 + 12; 14 = aire sobre el texto en su fila
                let titleH: CGFloat = parent.hasPlayingNextSubtitle ? 38 : 22
                let titleTop = header.frame.minY + 54
                let textTop = attrs.frame.minY + 14
                autoplayStuck = textTop <= titleTop
                push = min(titleH, max(0, titleTop + titleH - textTop))
            }
            sticky.update(push: push, stuck: autoplayStuck)

            for case let cell as QueueItemCell in cv.visibleCells {
                // La celda arrastrada flota por encima de todos los headers, sin recorte.
                // Se compara la celda: durante el movimiento los indexPath ya no
                // coinciden con el snapshot.
                if cell === draggingCell {
                    cell.fade.update(QueueRowFadeState())
                    cell.layer.zPosition = 200
                    continue
                }

                cell.layer.zPosition = 0
                let section = cv.indexPath(for: cell)?.section
                    ?? (cell.frame.minY >= currentMaxY ? Section.upcoming.rawValue : Section.current.rawValue)

                var edge = topEdge
                var topFade: CGFloat = 0
                if section == Section.current.rawValue {
                    topFade = ramp(offsetY - currentAnchorY())
                } else if let headerMaxY = headerMaxYBySection[section] {
                    edge = max(topEdge, headerMaxY)
                    topFade = section == Section.history.rawValue
                        ? ramp(topEdge)
                        : ramp(offsetY - pillsPinOffsetY())
                }
                // "Seguir reproduciendo": siempre hay una franja suave bajo el título,
                // que crece con el scroll en vez de aparecer de golpe.
                if section == Section.upcoming.rawValue {
                    edge -= 8
                    topFade = 18 + topFade * (Self.fadeHeight - 18) / Self.fadeHeight
                }
                var clipTop = edge - cell.frame.minY
                if cell.isAutoplayHeader {
                    // Entra sobre la zona del título; ya fijo, lo dibuja el header
                    clipTop = autoplayStuck ? cell.bounds.height + 1 : topEdge - cell.frame.minY
                    topFade = 0
                }

                // Posición en pantalla: las vecinas se mueven con animación
                let shownFrame = cell.layer.presentation()?.frame ?? cell.frame
                let dragged = draggingCell?.frame

                cell.fade.update(QueueRowFadeState(
                    clipTop: clipTop + topFade > 0.5 ? clipTop : nil,
                    topFade: topFade,
                    bottomEdge: bottomEdge - cell.frame.minY,
                    bottomFade: Self.fadeHeight,
                    holeTop: dragged.map { $0.minY - shownFrame.minY },
                    holeBottom: dragged.map { $0.maxY - shownFrame.minY }
                ))
            }
        }

        // MARK: Selection

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard !isReordering, let item = dataSource?.itemIdentifier(for: indexPath) else { return }
            switch item {
            case .history(let trackID):
                guard let track = historyLookup[trackID] else { return }
                lightGenerator.impactOccurred()
                parent.onTapHistory(track)
            case .upcoming(let uuid):
                guard let entry = upcomingLookup[uuid] else { return }
                lightGenerator.impactOccurred()
                parent.onTapUpcoming(entry.queueIndex)
            case .current, .autoplayHeader:
                break
            }
        }

        // MARK: Drag Reorder (UILongPressGestureRecognizer minimumPressDuration = 0)

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === reorderGesture,
                  let cv = collectionView,
                  !isReordering else { return false }

            let pt = gestureRecognizer.location(in: cv)
            guard let ip = cv.indexPathForItem(at: pt),
                  ip.section == Section.upcoming.rawValue,
                  dataSource?.itemIdentifier(for: ip) != .autoplayHeader,
                  let cell = cv.cellForItem(at: ip) else {
                return false
            }

            // Solo aceptar toques dentro del área de las 3 rayitas (44×56 + margen derecho 18 pt)
            let ptInCell = cv.convert(pt, to: cell)
            let handleMinX = cell.bounds.width - 18 - 44
            return ptInCell.x >= handleMinX && ptInCell.y >= 0 && ptInCell.y <= cell.bounds.height
        }

        @objc private func handleReorderGesture(_ gesture: UILongPressGestureRecognizer) {
            guard let cv = collectionView else { return }
            let location = gesture.location(in: cv)

            switch gesture.state {
            case .began:
                guard let ip = cv.indexPathForItem(at: location),
                      ip.section == Section.upcoming.rawValue,
                      let item = dataSource?.itemIdentifier(for: ip) else { return }

                lightGenerator.impactOccurred()
                selectionGenerator.prepare()

                isReordering = true
                draggingItem = item
                draggingIndexPath = ip
                lastProposedMoveIndexPath = ip
                // X fija en el centro: la fila no se desplaza de lado
                dragStartX = cv.bounds.midX
                lastDragTouchInCV = location

                draggingCell = cv.cellForItem(at: ip) as? QueueItemCell
                parent.onReorderingChanged(true)

                cv.beginInteractiveMovementForItem(at: ip)
                if let cell = draggingCell {
                    cell.fade.update(QueueRowFadeState())
                    cell.layer.zPosition = 200
                    cell.setDragHighlighted(true, animated: true)
                }
                startAutoScroll()

            case .changed:
                guard isReordering else { return }
                lastDragTouchInCV = location
                // Eje X fijo: movimiento vertical 1:1
                cv.updateInteractiveMovementTargetPosition(dragTarget(forY: location.y))

            case .ended:
                guard isReordering else { return }
                stopAutoScroll()
                cv.endInteractiveMovement()
                finishReorderCleanup()

            case .cancelled, .failed:
                guard isReordering else { return }
                stopAutoScroll()
                cv.cancelInteractiveMovement()
                finishReorderCleanup()

            default:
                break
            }
        }

        private func dragTarget(forY y: CGFloat) -> CGPoint {
            guard let cv = collectionView,
                  let header = cv.supplementaryView(
                    forElementKind: UICollectionView.elementKindSectionHeader,
                    at: IndexPath(item: 0, section: Section.upcoming.rawValue)
                  ) else { return CGPoint(x: dragStartX, y: y) }
            let halfRow = (draggingCell?.bounds.height ?? 56) / 2
            return CGPoint(x: dragStartX, y: max(y, header.frame.maxY + halfRow))
        }

        func cancelActiveReorder() {
            guard isReordering else { return }
            stopAutoScroll()
            collectionView?.cancelInteractiveMovement()
            finishReorderCleanup()
        }

        private func finishReorderCleanup() {
            if let ip = draggingIndexPath,
               let cell = collectionView?.cellForItem(at: ip) as? QueueItemCell {
                cell.setDragHighlighted(false, animated: true)
                cell.layer.zPosition = 0
            }
            // Limpia cualquier otra celda que pudiera quedar resaltada
            if let cv = collectionView {
                for case let cell as QueueItemCell in cv.visibleCells {
                    cell.setDragHighlighted(false, animated: false)
                    cell.layer.zPosition = 0
                }
            }
            isReordering = false
            draggingItem = nil
            draggingCell = nil
            draggingIndexPath = nil
            lastProposedMoveIndexPath = nil
            parent.onReorderingChanged(false)
            applyHeaderClipMasks()

            if hasPendingSnapshot {
                hasPendingSnapshot = false
                applySnapshot(animated: true, forceInitialOffset: false)
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
            atCurrentIndexPath currentIndexPath: IndexPath,
            toProposedIndexPath proposedIndexPath: IndexPath
        ) -> IndexPath {
            let upcomingSection = Section.upcoming.rawValue
            let count = dataSource?.snapshot().numberOfItems(inSection: .upcoming) ?? 0
            guard count > 0 else { return IndexPath(item: 0, section: upcomingSection) }

            let clampedRow: Int
            if proposedIndexPath.section < upcomingSection {
                clampedRow = 0
            } else if proposedIndexPath.section > upcomingSection {
                clampedRow = count - 1
            } else {
                clampedRow = max(0, min(count - 1, proposedIndexPath.item))
            }

            let clamped = IndexPath(item: clampedRow, section: upcomingSection)
            if clamped != lastProposedMoveIndexPath {
                lastProposedMoveIndexPath = clamped
                selectionGenerator.selectionChanged()
                selectionGenerator.prepare()
            }
            return clamped
        }

        private func handleDidReorder(_ transaction: NSDiffableDataSourceTransaction<Section, Item>) {
            guard let sectionTx = transaction.sectionTransactions.first(where: { $0.sectionIdentifier == .upcoming }) else {
                return
            }
            let initial = sectionTx.initialSnapshot.items.filter { $0 != .autoplayHeader }
            let final = sectionTx.finalSnapshot.items.filter { $0 != .autoplayHeader }
            guard initial.count == final.count, initial != final else {
                // Solo cruzó el encabezado: hay que devolverlo a su lugar
                hasPendingSnapshot = true
                return
            }

            // Detectar el elemento movido comparando la posición del item arrastrado o el cambio de índice
            var movedItem: Item? = draggingItem
            if let m = movedItem, !initial.contains(m) || !final.contains(m) {
                movedItem = nil
            }
            if movedItem == nil {
                for diff in sectionTx.difference {
                    if case .remove(_, let element, _) = diff {
                        movedItem = element
                        break
                    }
                }
            }
            guard let item = movedItem,
                  let fromRow = initial.firstIndex(of: item),
                  let toRow = final.firstIndex(of: item),
                  fromRow != toRow else {
                return
            }

            let absFrom = parent.currentIndex + 1 + fromRow
            let absTo = parent.currentIndex + 1 + toRow
            hasPendingSnapshot = false
            parent.onMoveUpcoming(absFrom, absTo)
        }

        // MARK: Edge Autoscroll

        private func startAutoScroll() {
            stopAutoScroll()
            let link = CADisplayLink(target: self, selector: #selector(autoScrollTick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func stopAutoScroll() {
            displayLink?.invalidate()
            displayLink = nil
        }

        @objc private func autoScrollTick() {
            guard isReordering, let cv = collectionView else { return }

            // Recorta en cada tick, haya o no auto-scroll
            defer {
                cv.layoutIfNeeded()
                applyHeaderClipMasks()
            }

            let visibleTop = cv.contentOffset.y + 100
            let visibleBottom = cv.contentOffset.y + cv.bounds.height - 56
            let fingerY = lastDragTouchInCV.y

            var delta: CGFloat = 0
            if fingerY < visibleTop {
                let ratio = min(1, (visibleTop - fingerY) / 56)
                delta = -max(2, ratio * 10)
            } else if fingerY > visibleBottom {
                let ratio = min(1, (fingerY - visibleBottom) / 56)
                delta = max(2, ratio * 10)
            }

            guard delta != 0 else { return }
            let minY = -cv.adjustedContentInset.top
            let maxY = max(minY, cv.contentSize.height + cv.contentInset.bottom - cv.bounds.height)
            let nextY = max(minY, min(maxY, cv.contentOffset.y + delta))
            guard abs(nextY - cv.contentOffset.y) > 0.2 else { return }

            let actualDelta = nextY - cv.contentOffset.y
            cv.contentOffset.y = nextY
            lastDragTouchInCV.y += actualDelta
            cv.updateInteractiveMovementTargetPosition(dragTarget(forY: lastDragTouchInCV.y))
        }

        // MARK: Context Menu (excluye las 3 rayitas)

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard !isReordering,
                  let ip = indexPaths.first,
                  ip.section == Section.upcoming.rawValue,
                  let item = dataSource?.itemIdentifier(for: ip),
                  case .upcoming(let uuid) = item,
                  let entry = upcomingLookup[uuid],
                  let cell = collectionView.cellForItem(at: ip) else {
                return nil
            }

            // Excluir zona de las 3 rayitas
            let ptInCell = collectionView.convert(point, to: cell)
            let handleMinX = cell.bounds.width - 18 - 44
            if ptInCell.x >= handleMinX {
                return nil
            }

            let idx = entry.queueIndex
            let qTrack = entry.track
            let isCurrent = idx == parent.currentIndex && qTrack.id == parent.currentTrack.id
            let parentRef = parent

            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                var actions: [UIAction] = []

                actions.append(UIAction(
                    title: parentRef.localize("Reproducir ahora", "Play Now", "Tocar agora"),
                    image: UIImage(systemName: "play.fill")
                ) { _ in
                    parentRef.onTapUpcoming(idx)
                })

                if idx > 0 {
                    actions.append(UIAction(
                        title: parentRef.localize("Subir en cola", "Move Up", "Subir na fila"),
                        image: UIImage(systemName: "arrow.up")
                    ) { _ in
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        parentRef.onMoveUpcoming(idx, idx - 1)
                    })
                }

                if idx + 1 < parentRef.totalQueueCount {
                    actions.append(UIAction(
                        title: parentRef.localize("Bajar en cola", "Move Down", "Descer na fila"),
                        image: UIImage(systemName: "arrow.down")
                    ) { _ in
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        parentRef.onMoveUpcoming(idx, idx + 1)
                    })
                }

                let fav = parentRef.isFavorite(qTrack.id)
                actions.append(UIAction(
                    title: fav
                        ? parentRef.localize("Deshacer", "Undo", "Desfazer")
                        : parentRef.localize("Agregar a favoritas", "Add to Favorites", "Adicionar às favoritas"),
                    image: UIImage(systemName: fav ? "star.slash.fill" : "star")
                ) { _ in
                    parentRef.onToggleFavorite(qTrack)
                })

                if qTrack.code == "yt" || (qTrack.downloadURL ?? qTrack.streamURL) != nil {
                    actions.append(UIAction(
                        title: parentRef.localize("Descargar", "Download", "Baixar"),
                        image: UIImage(systemName: "arrow.down.circle")
                    ) { _ in
                        parentRef.onDownload(qTrack)
                    })
                }

                let hidden = parentRef.isNotRecommended(qTrack.id)
                actions.append(UIAction(
                    title: hidden
                        ? parentRef.localize("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                        : parentRef.localize("Sugerir menos", "Suggest Less", "Sugerir menos"),
                    image: UIImage(systemName: hidden ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                ) { _ in
                    parentRef.onToggleNotRecommended(qTrack)
                })

                if !isCurrent {
                    let removeAction = UIAction(
                        title: parentRef.localize("Eliminar de la cola", "Remove from Queue", "Remover da fila"),
                        image: UIImage(systemName: "trash"),
                        attributes: .destructive
                    ) { _ in
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        parentRef.onRemoveUpcoming(idx)
                    }
                    let destructiveMenu = UIMenu(options: .displayInline, children: [removeAction])
                    return UIMenu(children: actions + [destructiveMenu])
                }

                return UIMenu(children: actions)
            }
        }
    }
}
