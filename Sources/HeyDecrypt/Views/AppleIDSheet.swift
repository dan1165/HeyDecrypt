import SwiftUI

struct AppleIDSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var needsCode = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?

    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case email
        case password
        case code
    }

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        if needsCode {
            return !code.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return !email.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.account.signedIn {
                    signedInSections
                } else {
                Section {
                    if needsCode {
                        TextField("Verification Code", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($focus, equals: .code)
                            .onChange(of: code) { newValue in
                                let digits = String(newValue.filter { $0.isNumber }.prefix(6))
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
                            .onSubmit { focus = .password }

                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($focus, equals: .password)
                            .submitLabel(.go)
                            .onSubmit { submit() }
                    }
                } header: {
                    Text(needsCode ? "Two-Factor Authentication" : "Apple ID")
                } footer: {
                    if needsCode {
                        if let infoMessage {
                            Text(infoMessage)
                        } else {
                            Text("Enter the 6-digit code sent to your devices.")
                        }
                    } else {
                        Text("Use the Apple ID signed into the App Store on this iPhone.")
                    }
                }

                if let errorMessage {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        Button {
                            dismiss()
                            model.selectedTab = .setup
                        } label: {
                            Label("Open Setup Diagnostics", systemImage: "wrench.and.screwdriver")
                        }
                    }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 8) {
                            Spacer()
                            if isSubmitting {
                                ProgressView()
                            }
                            Text(isSubmitting ? "Signing In…" : (needsCode ? "Verify & Sign In" : "Sign In"))
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }

                if needsCode {
                    Section {
                        Button("Use a Different Apple ID") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                needsCode = false
                                code = ""
                                errorMessage = nil
                                infoMessage = nil
                            }
                            focus = .email
                        }
                    }
                }
                }

            }
            .navigationTitle("Apple ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.account.signedIn ? "Done" : "Cancel") { dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(isSubmitting)
        .onAppear {
            if !model.account.signedIn {
                focus = needsCode ? .code : .email
            }
        }
    }

    @ViewBuilder
    private var signedInSections: some View {
        Section {
            if let name = model.account.name, !name.isEmpty {
                LabeledContent("Name", value: name)
            }
            if let email = model.account.email, !email.isEmpty {
                LabeledContent("Apple ID", value: email)
            }
        } header: {
            Text("Apple ID")
        }

        Section {
            Button(role: .destructive) {
                Task {
                    await model.logoutAppleID()
                    dismiss()
                }
            } label: {
                Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        isSubmitting = true
        errorMessage = nil
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedCode = needsCode ? code.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let submittedPassword = password
        Task {
            do {
                let result = try await model.login(email: trimmedEmail, password: submittedPassword, code: submittedCode)
                if result.requiresTwoFactor {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        needsCode = true
                        infoMessage = result.message ?? "Enter the 6-digit code sent to your devices."
                        code = ""
                        errorMessage = nil
                    }
                    isSubmitting = false
                    focus = .code
                } else if result.isAuthenticated {
                    isSubmitting = false
                    dismiss()
                } else {
                    isSubmitting = false
                    errorMessage = result.message ?? "Sign in did not complete. Try again."
                }
            } catch {
                isSubmitting = false
                errorMessage = error.heyDisplayMessage
                if needsCode { code = "" }
            }
        }
    }
}
