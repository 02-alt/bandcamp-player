#if os(iOS)
import SwiftUI
import PhotosUI

/// iOS profile editor (pushed from Edit Profile in the people sheet): a large avatar with an
/// "Edit Photo" button that picks from the Photos library, plus name & about editors.
struct ProfileDetailView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    @State private var photoItem: PhotosPickerItem?
    @State private var cropImage: PlatformImage?
    @State private var showCrop = false

    var body: some View {
        Form {
            // Avatar + Edit Photo — centred header, no row chrome.
            Section {
                VStack(spacing: Space.s4) {
                    avatar(size: 112)
                    PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                        Text("Edit Photo")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(p.text)
                            .padding(.vertical, 8).padding(.horizontal, Space.s5)
                            .background(Capsule().fill(p.glassFill))
                            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                    }
                    if state.profile.avatar != nil {
                        Button("Remove Photo", role: .destructive) {
                            state.profile.avatar = nil; state.saveProfile()
                        }
                        .font(.system(size: 13))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.s3)
                .listRowBackground(Color.clear)
            }

            // Name · About
            Section {
                NavigationLink {
                    ProfileFieldEditor(title: "Name", placeholder: "Your name",
                                       text: Binding(get: { state.profile.name },
                                                     set: { state.profile.name = $0 }),
                                       multiline: false,
                                       onCommit: { state.saveProfile() })
                } label: {
                    Label {
                        Text(state.profile.hasName ? state.profile.name : "Name")
                            .foregroundStyle(state.profile.hasName ? p.text : p.muted)
                    } icon: { Image(systemName: "person") }
                }
                NavigationLink {
                    ProfileFieldEditor(title: "About", placeholder: "Add a few words about yourself",
                                       text: Binding(get: { state.profile.about },
                                                     set: { state.profile.about = $0 }),
                                       multiline: true,
                                       onCommit: { state.saveProfile() })
                } label: {
                    Label {
                        Text(state.profile.about.isEmpty ? "About" : state.profile.about)
                            .foregroundStyle(state.profile.about.isEmpty ? p.muted : p.text)
                            .lineLimit(1)
                    } icon: { Image(systemName: "pencil") }
                }
            } footer: {
                Text("Your profile shows up on recaps and shared links.")
            }
        }
        .cabinPage()
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = PlatformImage(data: data) {
                    cropImage = img
                    showCrop = true
                }
                photoItem = nil
            }
        }
        .sheet(isPresented: $showCrop) {
            if let img = cropImage {
                ProfileCropSheet(image: img,
                                 onCancel: { showCrop = false; cropImage = nil },
                                 onCrop: { data in
                    state.profile.avatar = data
                    state.saveProfile()
                    showCrop = false
                    cropImage = nil
                })
                .environment(\.palette, p)
            }
        }
    }

    private func avatar(size: CGFloat) -> some View {
        ZStack {
            Circle().fill(p.glassFill)
            if let img = state.profile.avatarImage {
                Image(platformImage: img).resizable().scaledToFill().clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.4)).foregroundStyle(p.muted2)
            }
            Circle().strokeBorder(p.edgeSoft, lineWidth: 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A single-field editor pushed from the profile screen. Commits on disappear.
private struct ProfileFieldEditor: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var multiline: Bool = false
    var onCommit: () -> Void
    @Environment(\.palette) private var p
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                if multiline {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focused)
                } else {
                    TextField(placeholder, text: $text)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { onCommit() }
                }
            }
        }
        .cabinPage()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
        .onAppear { focused = true }
        .onDisappear { onCommit() }
    }
}
#endif
