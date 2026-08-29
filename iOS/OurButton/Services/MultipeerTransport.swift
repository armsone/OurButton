import Foundation
import MultipeerConnectivity

/// MultipeerConnectivity 기반 근거리 전송. 블루투스·피어 투 피어 Wi-Fi는 iOS가 관리하며
/// 앱이 활성 상태일 때만 동작한다. 같은 가족 공간(spaceID + secret)일 때만 광고·탐색·수락한다.
@MainActor
final class MultipeerTransport: NSObject, CallTransport {
    static let serviceType = "ddbutton"

    private(set) var status: TransportStatus = .idle {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }
    var onEvent: ((CallEvent) -> Void)?
    var onStatusChange: ((TransportStatus) -> Void)?

    private var space: FamilySpace?
    private var peerID: MCPeerID?
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private let instanceID = UUID().uuidString
    private var discoveredPeers: [String: MCPeerID] = [:]
    private var lastInvitation: [String: Date] = [:]
    private var connectionTask: Task<Void, Never>?
    private var recentEvents: [UUID: (event: CallEvent, expiresAt: Date)] = [:]
    private var retryTasks: [UUID: Task<Void, Never>] = [:]

    func start(space: FamilySpace, displayName: String) {
        stop()
        self.space = space

        let name = String(displayName.prefix(20)).isEmpty ? "가족" : String(displayName.prefix(20))
        let peer = MCPeerID(displayName: name)
        peerID = peer

        let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session

        let info = ["space": space.id.uuidString, "instance": instanceID]
        let advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: info, serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser

        let browser = MCNearbyServiceBrowser(peer: peer, serviceType: Self.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser

        connectionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { return }
                self.inviteDisconnectedPeers()
            }
        }

        status = .searching
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        connectionTask?.cancel()
        retryTasks.values.forEach { $0.cancel() }
        advertiser = nil
        browser = nil
        session = nil
        peerID = nil
        discoveredPeers.removeAll()
        lastInvitation.removeAll()
        recentEvents.removeAll()
        retryTasks.removeAll()
        space = nil
        status = .idle
    }

    func send(_ event: CallEvent) throws {
        if event.kind != .presence {
            recentEvents[event.id] = (event, .now.addingTimeInterval(30))
            scheduleRetries(for: event)
        }
        guard let session, !session.connectedPeers.isEmpty else {
            throw TransportError.noPeers
        }
        try send(event, to: session.connectedPeers)
    }

    private func send(_ event: CallEvent, to peers: [MCPeerID]) throws {
        guard let session, !peers.isEmpty else { throw TransportError.noPeers }
        let data = try CallEventCoder.encode(event)
        do {
            try session.send(data, toPeers: peers, with: .reliable)
        } catch {
            throw TransportError.sendFailed(error.localizedDescription)
        }
    }

    private func scheduleRetries(for event: CallEvent) {
        retryTasks[event.id]?.cancel()
        retryTasks[event.id] = Task { [weak self] in
            for delay in [1.0, 2.0, 4.0, 8.0, 12.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self,
                      let session = self.session, !session.connectedPeers.isEmpty else { continue }
                try? self.send(event, to: session.connectedPeers)
            }
            guard let self else { return }
            self.retryTasks.removeValue(forKey: event.id)
            self.pruneRecentEvents()
        }
    }

    private var inviteContext: Data? {
        guard let space else { return nil }
        return Data("\(space.id.uuidString):\(space.secret)".utf8)
    }

    private func handleReceived(_ data: Data) {
        guard let event = try? CallEventCoder.decode(data),
              event.spaceID == space?.id else { return }
        onEvent?(event)
    }

    private func updateConnectionCount() {
        let count = session?.connectedPeers.count ?? 0
        status = count > 0 ? .connected(peerCount: count) : .searching
    }

    private func inviteDisconnectedPeers() {
        guard let browser, let session else { return }
        let now = Date()
        for (remoteInstance, peer) in discoveredPeers {
            guard instanceID < remoteInstance,
                  !session.connectedPeers.contains(peer),
                  now.timeIntervalSince(lastInvitation[remoteInstance] ?? .distantPast) >= 6 else { continue }
            lastInvitation[remoteInstance] = now
            browser.invitePeer(peer, to: session, withContext: inviteContext, timeout: 12)
        }
    }

    private func replayRecentEvents(to peer: MCPeerID) {
        pruneRecentEvents()
        for recent in recentEvents.values {
            try? send(recent.event, to: [peer])
        }
    }

    /// 앱 복귀 시 탐색 광고를 새로 알리고 끊어진 피어 초대를 즉시 재시도한다.
    func refreshConnections() {
        guard space != nil else { return }
        advertiser?.stopAdvertisingPeer()
        advertiser?.startAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
        inviteDisconnectedPeers()
        updateConnectionCount()
    }

    private func pruneRecentEvents() {
        let now = Date()
        recentEvents = recentEvents.filter { $0.value.expiresAt > now }
    }
}

extension MultipeerTransport: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            self.updateConnectionCount()
            if state == .connected {
                self.replayRecentEvents(to: peerID)
            } else if state == .notConnected {
                self.inviteDisconnectedPeers()
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.handleReceived(data) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension MultipeerTransport: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                                didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?,
                                invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard let expected = self.inviteContext, context == expected else {
                invitationHandler(false, nil)
                return
            }
            invitationHandler(true, self.session)
        }
    }
}

extension MultipeerTransport: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        let spaceString = info?["space"]
        let remoteInstance = info?["instance"]
        Task { @MainActor in
            guard let space = self.space,
                  spaceString == space.id.uuidString,
                  let remoteInstance, remoteInstance != self.instanceID else { return }
            self.discoveredPeers[remoteInstance] = peerID
            self.inviteDisconnectedPeers()
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in
            let lost = self.discoveredPeers
                .filter { $0.value == peerID }
                .map(\.key)
            lost.forEach {
                self.discoveredPeers.removeValue(forKey: $0)
                self.lastInvitation.removeValue(forKey: $0)
            }
        }
    }
}
