import SwiftUI

struct TestFlightView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var testFlight: TestFlightManager

    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var showSignOutConfirmation = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case email
        case password
        case code
    }

    private var canSubmit: Bool {
        if testFlight.requiresCode {
            return !testFlight.isVerifyingCode &&
                code.trimmingCharacters(in: .whitespacesAndNewlines).count == 6
        }
        return !testFlight.isLoggingIn &&
            !testFlight.isVerifyingCode &&
            !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !password.isEmpty
    }

    private var showsSubmitSpinner: Bool {
        testFlight.requiresCode ? testFlight.isVerifyingCode : testFlight.isLoggingIn
    }

    private var submitTitle: String {
        if testFlight.requiresCode {
            return testFlight.isVerifyingCode ? "Verifying…" : "Verify & Sign In"
        }
        return testFlight.isLoggingIn ? "Signing In…" : "Sign In"
    }

    private var jobSheetPresented: Binding<Bool> {
        Binding(
            get: { model.activeJobID != nil },
            set: { if !$0 { model.dismissActiveJob() } }
        )
    }

    private var phoneSheetPresented: Binding<Bool> {
        Binding(
            get: { !testFlight.phoneOptions.isEmpty },
            set: { _ in }
        )
    }

    private var rowMode: StoreAppRow.Mode {
        if model.isProcessingJob { return .busy }
        if model.stagingAvailable { return .ready }
        return .setup
    }

    var body: some View {
        Group {
            if testFlight.isLoggedIn {
                signedInList
            } else {
                signInForm
            }
        }
        .navigationTitle("TestFlight")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if testFlight.isLoggedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if testFlight.isLoadingCatalog {
                            ProgressView()
                        } else {
                            Button {
                                Task { await testFlight.refreshCatalog(force: true) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .accessibilityLabel("Refresh TestFlight Apps")
                        }
                        Button(role: .destructive) {
                            showSignOutConfirmation = true
                        } label: {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                        }
                        .accessibilityLabel("Sign Out of TestFlight")
                    }
                }
            }
        }
        .confirmationDialog("Sign Out of TestFlight?", isPresented: $showSignOutConfirmation) {
            Button("Sign Out", role: .destructive) {
                testFlight.logout()
                email = ""
                password = ""
                code = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the saved TestFlight session from this iPhone.")
        }
        .sheet(isPresented: phoneSheetPresented) {
            phonePickerSheet
        }
        .sheet(isPresented: jobSheetPresented) {
            JobProgressView()
                .environmentObject(model)
        }
        .onChange(of: testFlight.requiresCode) { newValue in
            focus = newValue ? .code : .email
        }
        .onChange(of: testFlight.isLoggedIn) { loggedIn in
            if !loggedIn { focus = .email }
        }
    }

    // MARK: - Sign in

    private var signInForm: some View {
        Form {
            Section {
                if testFlight.requiresCode {
                    TextField("Verification Code", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focus, equals: .code)
                        .disabled(testFlight.isVerifyingCode)
                        .onChange(of: code) { newValue in
                            let digits = String(newValue.filter(\.isNumber).prefix(6))
                            if digits != newValue { code = digits }
                        }
                } else {
                    TextField("Apple ID", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .submitLabel(.next)
                        .disabled(testFlight.isLoggingIn)
                        .onSubmit { focus = .password }

                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .disabled(testFlight.isLoggingIn)
                        .onSubmit { signIn() }
                }
            } header: {
                Text(testFlight.requiresCode ? "Two-Factor Authentication" : "Apple ID")
            } footer: {
                if testFlight.requiresCode {
                    Text("Enter the 6-digit code sent to your devices.")
                } else {
                    Text("Use the Apple ID that has TestFlight access and is signed into the App Store on this iPhone.")
                }
            }

            if let error = testFlight.errorMessage {
                errorSection(error)
            }

            Section {
                Button {
                    if testFlight.requiresCode {
                        testFlight.submitCode(code)
                        code = ""
                    } else {
                        signIn()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        if showsSubmitSpinner {
                            ProgressView()
                        }
                        Text(submitTitle)
                        Spacer()
                    }
                }
                .disabled(!canSubmit)
            }

            if testFlight.requiresCode {
                Section {
                    Button("Use a Different Apple ID") {
                        testFlight.cancelLogin()
                        password = ""
                        code = ""
                    }
                    .disabled(testFlight.isVerifyingCode)
                }
            }
        }
        .onAppear {
            focus = testFlight.requiresCode ? .code : .email
        }
    }

    private func signIn() {
        guard canSubmit else { return }
        focus = nil
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await testFlight.login(email: trimmed, password: password)
            if testFlight.isLoggedIn {
                password = ""
                model.resumeQueueIfPossible()
            }
        }
    }

    private func errorSection(_ error: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button {
                model.selectedTab = .setup
            } label: {
                Label("Open Setup Diagnostics", systemImage: "wrench.and.screwdriver")
            }
        }
    }

    // MARK: - Signed in

    private var signedInList: some View {
        List {
            Section {
                if let email = testFlight.accountEmail {
                    LabeledContent("Apple ID", value: email)
                }
                if testFlight.isLoadingCatalog && testFlight.apps.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading TestFlight Apps…")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("TestFlight Account")
            }

            if let error = testFlight.errorMessage {
                errorSection(error)
            }

            if testFlight.apps.isEmpty {
                if !testFlight.isLoadingCatalog {
                    Section {
                        EmptyStateView(
                            icon: "airplane",
                            title: "No TestFlight Apps",
                            message: "Sign in with an Apple ID that has TestFlight access."
                        )
                    }
                }
            } else {
                Section {
                    ForEach(testFlight.apps) { app in
                        TestFlightAppRow(
                            app: app,
                            iconURL: testFlight.iconURLs[app.id],
                            mode: rowMode,
                            onDecrypt: { model.beginTestFlightJob(app) },
                            onSetup: { model.selectedTab = .setup }
                        )
                    }
                } header: {
                    Text("\(testFlight.apps.count) \(testFlight.apps.count == 1 ? "App" : "Apps")")
                } footer: {
                    Text("TestFlight builds are downloaded and decrypted on this iPhone.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await testFlight.refreshCatalog(force: true)
        }
        .task {
            await testFlight.refreshCatalog()
        }
    }

    private var phonePickerSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(testFlight.phoneOptions) { phone in
                        Button(phone.displayNumber) {
                            testFlight.selectPhone(phone)
                        }
                    }
                } footer: {
                    Text("Apple will send the verification code to this number.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Choose Phone Number")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        testFlight.cancelPhoneSelection()
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .presentationDetents([.medium])
    }
}

struct TestFlightAppRow: View {
    let app: TFBetaApp
    let iconURL: URL?
    let mode: StoreAppRow.Mode
    let onDecrypt: () -> Void
    let onSetup: () -> Void

    private var subtitle: String {
        var parts: [String] = []
        if let version = app.latestVersion, !version.isEmpty {
            parts.append("v\(version)")
        }
        if app.buildCount > 0 {
            parts.append("\(app.buildCount) \(app.buildCount == 1 ? "build" : "builds")")
        }
        if let size = app.fileSizeBytes, size > 0 {
            parts.append(size.byteCountText)
        }
        return parts.isEmpty ? "TestFlight" : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: iconURL, size: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let developer = app.developerName, !developer.isEmpty {
                    Text(developer)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else if !app.bundleID.isEmpty {
                    Text(app.bundleID)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            if !app.isDownloadable {
                Text("Unavailable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                switch mode {
                case .ready:
                    Button("Decrypt", action: onDecrypt)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                case .setup:
                    Button("Setup", action: onSetup)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                case .busy:
                    ProgressView()
                }
            }
        }
        .padding(.vertical, 2)
    }
}
