import SwiftUI

struct SignInView: View {
    private enum Field { case email, password, code }

    @Environment(AppModel.self) private var app
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                form
                Text("Arcsecond is an independent app and isn't affiliated with Parsec. Your password goes only to Parsec and is never saved.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: verticalSizeClass == .compact ? .top : .center) { height, _ in height }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background { backdrop }
        // The picture is a night scene, so the controls over it are too.
        .environment(\.colorScheme, .dark)
        .onChange(of: app.signInStep) { _, step in
            code = ""
            focus = step == .twoFactor ? .code : nil
        }
        .onChange(of: app.signInError) { _, error in
            // A wrong code is quicker to retype than to correct.
            guard error != nil, app.signInStep == .twoFactor else { return }
            code = ""
            focus = .code
        }
    }

    private var backdrop: some View {
        Image(.nightSky)
            .resizable()
            .scaledToFill()
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom) }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text("Arcsecond")
                .font(.system(.largeTitle, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Your PC, however far away")
                .font(.title3)
                .opacity(0.8)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
    }

    private var form: some View {
        VStack(spacing: 14) {
            if app.signInStep == .twoFactor { codeFields } else { credentialFields }

            if let error = app.signInError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Color(red: 1, green: 0.76, blue: 0.66))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }

            Button(action: submit) {
                ZStack {
                    Text(app.signInStep == .twoFactor ? "Continue" : "Sign in").opacity(app.isSigningIn ? 0 : 1)
                    if app.isSigningIn { ProgressView().tint(.onSignal) }
                }
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
            }
            .primaryAction()
            .disabled(!canSubmit)
            .padding(.top, 4)

            if app.signInStep == .twoFactor {
                Button("Use a different account") { app.cancelTwoFactor() }
                    .font(.callout)
                    .foregroundStyle(.white)
                    .frame(minHeight: 44)
            }
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
        .animation(.smooth, value: app.signInStep)
        .animation(.smooth, value: app.signInError)
    }

    @ViewBuilder private var credentialFields: some View {
        TextField("Email", text: $email, prompt: prompt("Email"))
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focus, equals: .email)
            .submitLabel(.next)
            .onSubmit { focus = .password }
            .modifier(FieldStyle())
            .accessibilityLabel("Email")
        SecureField("Password", text: $password, prompt: prompt("Password"))
            .textContentType(.password)
            .focused($focus, equals: .password)
            .submitLabel(.go)
            .onSubmit(submit)
            .modifier(FieldStyle())
            .accessibilityLabel("Password")
    }

    @ViewBuilder private var codeFields: some View {
        Text("Enter the code from your authenticator app.")
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        TextField("Code", text: $code, prompt: prompt("123456"))
            .textContentType(.oneTimeCode)
            .keyboardType(.numberPad)
            .font(.title2.monospacedDigit())
            .focused($focus, equals: .code)
            .modifier(FieldStyle())
            .accessibilityLabel("Code")
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(.white.opacity(0.6)) }

    private var canSubmit: Bool {
        guard !app.isSigningIn else { return false }
        return app.signInStep == .twoFactor ? code.filter(\.isNumber).count >= 6 : email.contains("@") && !password.isEmpty
    }

    private func submit() {
        guard canSubmit else {
            // Return was pressed early: go to whatever is still missing, once the field has let go of the keyboard.
            if !app.isSigningIn, app.signInStep == .credentials {
                Task { focus = email.contains("@") ? .password : .email }
            }
            return
        }
        focus = nil
        Task {
            await app.signIn(email: email, password: password, code: app.signInStep == .twoFactor ? code : nil)
            if app.isSignedIn { password = "" }
        }
    }

    private struct FieldStyle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(.black.opacity(0.28), in: .rect(cornerRadius: 16))
        }
    }
}
