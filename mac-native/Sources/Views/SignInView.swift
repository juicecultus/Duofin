import JellyfinAPI
import SwiftUI

struct SignInView: View {

    @Environment(AppSession.self)
    private var session

    @AppStorage("lastServerAddress")
    private var address = ""
    @State
    private var username = ""
    @State
    private var password = ""
    @State
    private var server: (client: JellyfinClient, name: String?)?
    @State
    private var quickConnectCode: String?
    @State
    private var isWorking = false
    @State
    private var error: String?
    @State
    private var quickConnectTask: Task<Void, Never>?
    @State private var nearby: [JellyfinClient.PublicServer] = []
    @State private var scanID = UUID()
    @State private var scanning = true
    @State private var scanFailed = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [.indigo.opacity(0.55), .purple.opacity(0.35), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "play.tv.fill")
                    .font(.system(size: 54))
                    .symbolRenderingMode(.hierarchical)
                Text("Reelfin").font(.largeTitle.bold())

                if let server {
                    credentials(server)
                } else {
                    connect
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(32)
            .frame(width: 420)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
        }
        .onDisappear { quickConnectTask?.cancel() }
    }

    // MARK: Server

    private var connect: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Nearby Servers").font(.headline)
                Spacer()
                if scanning {
                    ProgressView().controlSize(.small)
                }
                Button {
                    scanID = UUID()
                } label: {
                    Label("Search Again", systemImage: "arrow.clockwise")
                }
                .disabled(scanning || isWorking)
            }
            if nearby.isEmpty {
                Text(scanning ? "Looking for Jellyfin servers…" :
                    (scanFailed ? "Couldn’t search the local network." : "No servers found.") +
                    " Check Local Network access in System Settings or enter an address below.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(nearby) { item in
                            Button {
                                address = item.url.absoluteString
                                connectToServer()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "server.rack").font(.title2)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: item.name).font(.headline)
                                        Text(verbatim: item.url.absoluteString)
                                            .foregroundStyle(.secondary)
                                            .truncationMode(.middle)
                                    }
                                    .lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.bordered)
                            .disabled(isWorking)
                            .help(item.url.absoluteString)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(nearby.count, 3)) * 60)
            }
            Divider()
            Text("Enter a server address").frame(maxWidth: .infinity, alignment: .leading)
            TextField("Server address", text: $address, prompt: Text("http://192.168.1.10:8096"))
                .textFieldStyle(.roundedBorder)
                .textContentType(.URL)
                .disabled(isWorking)
                .onSubmit(connectToServer)
            Button(action: connectToServer) {
                Text("Connect").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
        }
        .task(id: scanID) {
            scanning = true
            scanFailed = false
            nearby.removeAll()
            do {
                for try await item in JellyfinClient.discover() {
                    guard !Task.isCancelled else { return }
                    let url = item.url
                    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                          let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil,
                          url.query == nil, url.fragment == nil, !item.id.isEmpty,
                          !nearby.contains(where: { $0.id == item.id || $0.url == url })
                    else { continue }
                    nearby.append(item)
                }
            } catch {
                guard !Task.isCancelled else { return }
                scanFailed = true
            }
            if !Task.isCancelled { scanning = false }
        }
    }

    private func connectToServer() {
        guard !isWorking else { return }
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text), url.host() != nil else {
            error = "That doesn't look like a server address."
            return
        }

        error = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            let client = session.makeClient(url: url)
            do {
                let info = try await client.send(Paths.getPublicSystemInfo).value
                server = (client, info.serverName)
                startQuickConnect(client)
            } catch {
                self.error = "Couldn't reach a Jellyfin server at that address. \(error.localizedDescription)"
            }
        }
    }

    // MARK: Credentials

    private func credentials(_ server: (client: JellyfinClient, name: String?)) -> some View {
        VStack(spacing: 14) {
            Text(server.name ?? server.client.configuration.url.host() ?? "Server")
                .font(.headline)

            if let quickConnectCode {
                VStack(spacing: 4) {
                    Text("Quick Connect").font(.caption).foregroundStyle(.secondary)
                    Text(quickConnectCode)
                        .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        .tracking(4)
                        .textSelection(.enabled)
                    Text("Enter this code in another signed-in Jellyfin app, under Settings › Quick Connect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(.quaternary, in: .rect(cornerRadius: 14))

                Text("or sign in").font(.caption).foregroundStyle(.secondary)
            }

            TextField("Username", text: $username)
                .textContentType(.username)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .onSubmit(signIn)

            Button(action: signIn) {
                Text("Sign In").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(username.isEmpty || isWorking)

            Button("Use a Different Server") {
                quickConnectTask?.cancel()
                password = ""
                quickConnectCode = nil
                self.server = nil
                error = nil
            }
            .buttonStyle(.link)
            .disabled(isWorking)
        }
        .textFieldStyle(.roundedBorder)
    }

    private func signIn() {
        guard let server, !username.isEmpty else { return }
        error = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let result = try await server.client.signIn(username: username, password: password)
                password = ""
                quickConnectTask?.cancel()
                try session.completeSignIn(client: server.client, result: result, serverName: server.name)
            } catch {
                self.error = "Sign in failed. Check your username and password."
            }
        }
    }

    private func startQuickConnect(_ client: JellyfinClient) {
        quickConnectTask?.cancel()
        quickConnectTask = Task {
            do {
                for try await event in client.quickConnect.connect() {
                    switch event {
                    case let .polling(code):
                        quickConnectCode = code
                    case let .authenticated(secret):
                        let result = try await client.signIn(quickConnectSecret: secret)
                        try session.completeSignIn(client: client, result: result, serverName: server?.name)
                    }
                }
            } catch {
                // Quick Connect may be disabled on the server; password sign-in still works.
                quickConnectCode = nil
            }
        }
    }
}
