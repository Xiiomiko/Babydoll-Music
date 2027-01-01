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

struct QueueCollectionView<MiniHeader: View, PillsRow: View, PlayingNextHeader: View>: UIViewRepresentable {
    let currentTrack: PlayableTrack
    let historyItems: [PlayableTrack]
    let upcomingItems: [QueueUpcomingItem]
    let currentIndex: Int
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
    /// El fade inferior lo hace cada fila en `applyHeaderClipMasks`.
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
        // Barra de arrastre: blur real + tinte, de borde a borde y sin esquinas redondeadas
        private let highlightView = UIVisualEffectView(effect: nil)
        private let tintOverlay = UIView()
        private let topHairline = UIView()
        private let bottomHairline = UIView()
        private var configuredAsUpcoming = false
        private var isDragHighlighted = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            clipsToBounds = false

            highlightView.isHidden = true
            highlightView.isUserInteractionEnabled = false

            tintOverlay.backgroundColor = UIColor.white.withAlphaComponent(0.08)
            topHairline.backgroundColor = UIColor.white.withAlphaComponent(0.14)
            bottomHairline.backgroundColor = UIColor.white.withAlphaComponent(0.14)
            highlightView.contentView.addSubview(tintOverlay)
            highlightView.contentView.addSubview(topHairline)
            highlightView.contentView.addSubview(bottomHairline)

            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: 4)
            layer.shadowRadius = 12
            layer.shadowOpacity = 0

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
                // Se anima `effect` y no `alpha`, porque alpha < 1 rompe el blur
                self.highlightView.effect = highlighted ? UIBlurEffect(style: .systemUltraThinMaterialDark) : nil
                self.highlightView.contentView.alpha = highlighted ? 1.0 : 0.0
                self.layer.shadowOpacity = highlighted ? 0.32 : 0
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
            layer.mask = nil
            layer.zPosition = 0
            setDragHighlighted(false, animated: false)
            setUpcomingHandleEnabled(false)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            highlightView.frame = bounds
            tintOverlay.frame = bounds
            layer.shadowPath = UIBezierPath(rect: bounds).cgPath
            sendSubviewToBack(highlightView)
            topHairline.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 0.5)
            bottomHairline.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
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

        func configure<V: View>(with rootView: V) {
            if let hc = hostingController {
                hc.rootView = AnyView(rootView)
            } else {
                let hc = UIHostingController(rootView: AnyView(rootView))
                hc.view.backgroundColor = .clear
                hc.view.translatesAutoresizingMaskIntoConstraints = false
                if #available(iOS 16.0, *) {
                    hc.sizingOptions = .intrinsicContentSize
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
                        heightDimension: .estimated(62)
                    )
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .estimated(62)
                    )
                    let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
                    let layoutSection = NSCollectionLayoutSection(group: group)
                    layoutSection.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0)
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
                    let headerSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .estimated(98)
                    )
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: headerSize,
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    header.pinToVisibleBounds = true
                    header.zIndex = 10
                    layoutSection.boundarySupplementaryItems = [header]
                    layoutSection.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 24, trailing: 0)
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
            cell.layer.mask = nil
            let isDragged = (item == draggingItem)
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
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(track.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(titleOpacity))
                                    .blendMode(textBlend)
                                    .lineLimit(1)
                                if track.isExplicit == true {
                                    ExplicitBadge(useVibrancy: textBlend == .plusLighter)
                                }
                            }
                            Text(track.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(Color.white.opacity(artistOpacity))
                                .vibrantSecondary(textBlend)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 26)
                    .frame(height: 56)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 56)

            case .current:
                cell.setUpcomingHandleEnabled(false)
                let miniHeader = parent.miniHeaderContent()
                cell.contentConfiguration = UIHostingConfiguration {
                    miniHeader
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .margins(.all, 0)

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
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(track.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(titleOpacity))
                                        .blendMode(textBlend)
                                        .lineLimit(1)
                                    if track.isExplicit == true {
                                        ExplicitBadge(useVibrancy: textBlend == .plusLighter)
                                    }
                                }
                                Text(track.artist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.white.opacity(artistOpacity))
                                    .vibrantSecondary(textBlend)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.white.opacity(isDragged ? 0.94 : artistOpacity))
                            .vibrantSecondary(iconsBlend)
                            .frame(width: 44, height: 56)
                    }
                    .padding(.leading, 26)
                    .padding(.trailing, 18)
                    .frame(height: 56)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 56)
            }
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
                    VStack(alignment: .leading, spacing: 12) {
                        pills
                        playingNext
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 8)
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
            let newVisualSig = "\(parent.currentTrack.id)|\(parent.titleOpacity)|\(parent.artistOpacity)|\(parent.textBlend)|\(parent.iconsBlend)|\(parent.isPlaying)"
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
            snapshot.appendItems(parent.upcomingItems.map { .upcoming(id: $0.uuid) }, toSection: .upcoming)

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
                case .current:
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
                return currentAnchorY() + 70
            }
            // 12 = contentInsets.bottom de la sección actual
            return max(currentAnchorY(), attrs.frame.maxY + 12 - cv.adjustedContentInset.top)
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

        // MARK: Crisp Clipping Mask Under Pinned Headers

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

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            let currentIP = IndexPath(item: 0, section: Section.current.rawValue)
            let currentMaxY = cv.layoutAttributesForItem(at: currentIP)?.frame.maxY ?? 0
            // El fade del historial crece con lo que ya pasó bajo el header (0 en reposo arriba)
            let historyFade = min(Self.fadeHeight, max(0, cv.contentOffset.y))
            // Fade inferior por vista (solo las que tocan el borde llevan máscara)
            let bottomEdge = cv.contentOffset.y + cv.bounds.height

            for ip in headerIndexPaths {
                guard let header = cv.supplementaryView(forElementKind: kind, at: ip) else { continue }
                applyMask(to: header, clipTop: nil, topFade: 0, bottomEdge: bottomEdge - header.frame.minY)
            }

            for cell in cv.visibleCells {
                // La celda arrastrada flota por encima de todos los headers, sin recorte.
                // Se compara la celda: durante el movimiento los indexPath ya no
                // coinciden con el snapshot.
                if cell === draggingCell {
                    cell.layer.mask = nil
                    cell.layer.zPosition = 200
                    continue
                }

                cell.layer.zPosition = 0
                let section = cv.indexPath(for: cell)?.section
                    ?? (cell.frame.minY >= currentMaxY ? Section.upcoming.rawValue : Section.current.rawValue)

                var clipTop: CGFloat?
                var topFade: CGFloat = 0
                if section == Section.history.rawValue || section == Section.upcoming.rawValue,
                   let headerMaxY = headerMaxYBySection[section] {
                    topFade = section == Section.history.rawValue ? historyFade : 0
                    let top = headerMaxY - cell.frame.minY
                    if top + topFade > 0.5 {
                        clipTop = top
                    }
                }

                applyMask(
                    to: cell,
                    clipTop: clipTop,
                    topFade: topFade,
                    bottomEdge: bottomEdge - cell.frame.minY
                )
            }

            CATransaction.commit()
        }

        /// Recorte superior (seco o difuminado) y fade inferior, en coordenadas de la celda.
        private func applyMask(to view: UIView, clipTop: CGFloat?, topFade: CGFloat, bottomEdge: CGFloat?) {
            let fade = Self.fadeHeight
            let height = view.bounds.height
            let needsBottom = bottomEdge.map { $0 - fade < height } ?? false
            guard clipTop != nil || needsBottom else {
                view.layer.mask = nil
                return
            }

            let startY = clipTop ?? -40
            let endY = max(startY + 1, height + 40)

            var points: [CGFloat] = [startY, endY]
            if let clipTop, topFade > 0 { points.append(clipTop + topFade) }
            if needsBottom, let bottomEdge { points += [bottomEdge - fade, bottomEdge] }
            points = points.filter { $0 >= startY && $0 <= endY }.sorted()

            let colors: [CGColor] = points.map { y in
                var alpha: CGFloat = 1
                if let clipTop, topFade > 0 {
                    alpha *= max(0, min(1, (y - clipTop) / topFade))
                }
                if needsBottom, let bottomEdge {
                    alpha *= max(0, min(1, (bottomEdge - y) / fade))
                }
                return UIColor.black.withAlphaComponent(alpha).cgColor
            }

            let mask = (view.layer.mask as? CAGradientLayer) ?? {
                let m = CAGradientLayer()
                view.layer.mask = m
                return m
            }()
            // Margen lateral amplio para no cortar la fila mientras se desliza para eliminar
            mask.frame = CGRect(x: -view.bounds.width, y: startY, width: view.bounds.width * 3, height: endY - startY)
            mask.colors = colors
            mask.locations = points.map { NSNumber(value: Double(($0 - startY) / (endY - startY))) }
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
            case .current:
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
                    cell.layer.mask = nil
                    cell.layer.zPosition = 200
                    cell.setDragHighlighted(true, animated: true)
                }
                startAutoScroll()

            case .changed:
                guard isReordering else { return }
                lastDragTouchInCV = location
                // Eje X fijo: movimiento vertical 1:1
                let fixedPoint = CGPoint(x: dragStartX, y: location.y)
                cv.updateInteractiveMovementTargetPosition(fixedPoint)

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
            let initial = sectionTx.initialSnapshot.items
            let final = sectionTx.finalSnapshot.items
            guard initial.count == final.count, initial != final else { return }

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
            cv.updateInteractiveMovementTargetPosition(CGPoint(x: dragStartX, y: lastDragTouchInCV.y))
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
                        ? parentRef.localize("Quitar de favoritas", "Remove Favorite", "Remover favorita")
                        : parentRef.localize("Agregar a favoritas", "Add to Favorites", "Adicionar às favoritas"),
                    image: UIImage(systemName: fav ? "star.fill" : "star")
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
