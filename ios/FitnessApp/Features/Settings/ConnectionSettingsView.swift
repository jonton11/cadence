import SwiftUI

struct SignInView: View {
    @ObservedObject var viewModel: ConnectionSettingsViewModel
    @FocusState private var focus: Field?
    private enum Field { case server, email, password }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "dumbbell.fill")
                        .font(.title2)
                        .foregroundStyle(FitnessPalette.accentInk)
                        .frame(width: 52, height: 52)
                        .background(FitnessPalette.accent, in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityHidden(true)
                    Text("Sign in to Cadence")
                        .font(.largeTitle.bold())
                    Text("Use the same account as the web app.")
                        .foregroundStyle(FitnessPalette.muted)
                }
                VStack(alignment: .leading, spacing: 18) {
                    field("Server address") {
                        TextField("https://fitness.example.com", text: $viewModel.serverURL)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .focused($focus, equals: .server)
                            .submitLabel(.next)
                            .onSubmit { focus = .email }
                    }
                    field("Email address") {
                        TextField("you@example.com", text: $viewModel.email)
                            .keyboardType(.emailAddress)
                            .textContentType(.username)
                            .focused($focus, equals: .email)
                            .submitLabel(.next)
                            .onSubmit { focus = .password }
                    }
                    field("Password") {
                        SecureField("Password", text: $viewModel.password)
                            .textContentType(.password)
                            .focused($focus, equals: .password)
                            .submitLabel(.go)
                            .onSubmit { if viewModel.canSubmit { submit() } }
                    }
                }
                .disabled(viewModel.isBusy)
                if let message = viewModel.errorMessage ?? viewModel.notice {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(viewModel.errorMessage == nil ? FitnessPalette.muted : FitnessPalette.danger)
                }
                Button(action: submit) {
                    HStack {
                        if viewModel.isBusy { ProgressView().tint(FitnessPalette.accentInk) }
                        Text("Sign in")
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.headline)
                .foregroundStyle(viewModel.canSubmit ? FitnessPalette.accentInk : FitnessPalette.muted)
                .background(
                    viewModel.canSubmit ? FitnessPalette.accent : FitnessPalette.line,
                    in: RoundedRectangle(cornerRadius: FitnessControls.radius)
                )
                .disabled(!viewModel.canSubmit)
            }
            .frame(maxWidth: 460)
            .padding(24)
            .padding(.top, 30)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(FitnessPalette.canvas.ignoresSafeArea())
    }

    private func field(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.subheadline.weight(.medium)).accessibilityHidden(true)
            content()
                .accessibilityLabel(label)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .background(FitnessPalette.surface, in: RoundedRectangle(cornerRadius: FitnessControls.radius))
                .overlay(RoundedRectangle(cornerRadius: FitnessControls.radius).stroke(FitnessPalette.line))
        }
    }

    private func submit() {
        focus = nil
        Task { await viewModel.signIn() }
    }
}

struct ConnectionSettingsView: View {
    @AppStorage(AppearancePreference.storageKey)
    private var appearancePreference = AppearancePreference.system
    @State private var confirmingSignOut = false
    @ObservedObject var viewModel: ConnectionSettingsViewModel
    @ObservedObject var healthSyncViewModel: HealthSyncViewModel

    var body: some View {
        Form {
            Section("Account") {
                if !viewModel.email.isEmpty {
                    Label(viewModel.email, systemImage: "person.crop.circle")
                        .textSelection(.enabled)
                }
                LabeledContent("Server", value: viewModel.serverURL)
                    .font(.subheadline)
                    .textSelection(.enabled)
                Button(role: .destructive) {
                    confirmingSignOut = true
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .disabled(viewModel.isBusy)
                .alert("Sign out of Cadence?", isPresented: $confirmingSignOut) {
                    Button("Cancel", role: .cancel) {}
                    Button("Sign out", role: .destructive) {
                        Task { await viewModel.signOut() }
                    }
                } message: {
                    Text("Workouts and routines stay on this iPhone. Sign back in to sync pending changes. Health Sync will turn off.")
                }
                if let error = viewModel.errorMessage {
                    Text(error).foregroundStyle(FitnessPalette.danger)
                }
            }
            Section("Appearance") {
                Picker("Appearance", selection: $appearancePreference) {
                    ForEach(AppearancePreference.allCases) { preference in
                        Text(preference.title).tag(preference)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            CheckInSettings()
            healthSection
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .fitnessChrome()
        .task { await viewModel.refreshAccount() }
    }

    private var healthSection: some View {
        Section("Apple Health") {
            Toggle("Health Sync", isOn: healthSyncEnabled)
                .disabled(!healthSyncViewModel.isAvailable || healthSyncViewModel.isSyncing)

            Text("Imports all weight and body fat measurements, plus the last 30 days of other data. Sync continues from there.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if healthSyncViewModel.isEnabled {
                Toggle("Import Oura workouts", isOn: Binding(
                    get: { healthSyncViewModel.ouraEnabled },
                    set: { enabled in Task { await healthSyncViewModel.setOuraEnabled(enabled) } }
                ))
                .disabled(healthSyncViewModel.isSyncing)
                Text("Sync Oura workouts and available heart rate, calories and distance to your server. Starts with the last 30 days.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let error = healthSyncViewModel.workoutError {
                    Text(error).font(.footnote).foregroundStyle(FitnessPalette.danger)
                }

                Toggle("Include nutrition", isOn: Binding(
                    get: { healthSyncViewModel.nutritionEnabled },
                    set: { enabled in Task { await healthSyncViewModel.setNutritionEnabled(enabled) } }
                ))
                .disabled(healthSyncViewModel.isSyncing)
                Text("Show calories, protein, carbs and fat on Today and sync them to your server. Starts with the last 30 days.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let progress = healthSyncViewModel.progress {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(progress.kind.title).font(.headline)
                        Spacer()
                        Text("\(progress.step) of \(healthSyncViewModel.syncKinds.count)")
                            .foregroundStyle(.secondary)
                    }
                    if healthSyncViewModel.isSyncing {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(progress.uploading ? "Uploading to Cadence" : "Reading Apple Health")
                        }
                    } else {
                        Text("Paused")
                    }
                    Text("\(progress.confirmed.formatted()) changes checked this sync")
                    if let date = progress.latestSample {
                        Text("Latest sample sent · \(date.formatted(date: .abbreviated, time: .omitted))")
                    }
                    if healthSyncViewModel.isSyncing {
                        Text("Keep Cadence open. If you leave, sync resumes when you return.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            } else {
                LabeledContent("Status", value: healthSyncViewModel.statusText)
            }

            if let lastSyncedAt = healthSyncViewModel.lastSyncedAt {
                LabeledContent(
                    "Last full sync",
                    value: lastSyncedAt.formatted(date: .abbreviated, time: .shortened)
                )
            }

            if healthSyncViewModel.isSyncing && healthSyncViewModel.progress != nil {
                Button("Pause sync") { healthSyncViewModel.pause() }
            } else if healthSyncViewModel.isEnabled {
                Button {
                    Task {
                        await healthSyncViewModel.syncNow()
                    }
                } label: {
                    Label(healthSyncViewModel.progress == nil ? "Sync Now" : "Resume sync", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(healthSyncViewModel.isSyncing)
            }

            if let errorMessage = healthSyncViewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else if let confirmationMessage = healthSyncViewModel.confirmationMessage {
                Text(confirmationMessage)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var healthSyncEnabled: Binding<Bool> {
        Binding(
            get: { healthSyncViewModel.isEnabled },
            set: { isEnabled in
                Task {
                    await healthSyncViewModel.setSyncEnabled(isEnabled)
                }
            }
        )
    }
}
