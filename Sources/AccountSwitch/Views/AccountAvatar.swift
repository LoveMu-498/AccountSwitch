import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct AccountAvatar: View {
    let profile: AccountProfile
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.12))
            if let data = profile.avatarData, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let emoji = profile.avatarEmoji {
                Text(emoji).font(.system(size: size * 0.58))
            } else if !profile.normalized.name.isEmpty {
                let letters = String(profile.normalized.name.prefix(2))
                let palette: [Color] = [.blue, .orange, .purple, .teal, .pink, .indigo]
                let tint = palette[Int(profile.id.uuid.15) % palette.count]
                Circle().fill(LinearGradient(colors: [tint.opacity(0.68), tint],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().fill(.black.opacity(0.12))
                Ellipse().fill(.white.opacity(0.14))
                    .frame(width: size * 1.5, height: size * 0.65)
                    .offset(x: size * 0.2, y: size * 0.53)
                Text(letters)
                    .font(.system(size: size * (letters.count == 1 ? 0.46 : 0.33), weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(width: size * 0.85)
            } else {
                Image(systemName: "person.fill").foregroundStyle(Color.accentColor)
            }
        }
        .font(.system(size: size * 0.48))
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    nonisolated static func loadImage(from data: Data) -> CGImage? {
        try? AvatarImageLoader.thumbnail(from: data)
    }

    static func encodeCrop(_ image: CGImage, rect: CGRect) -> Data? {
        guard let cropped = image.cropping(to: rect),
              let bitmap = CGContext(data: nil, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        bitmap.interpolationQuality = .high
        bitmap.draw(cropped, in: CGRect(x: 0, y: 0, width: 160, height: 160))
        guard let scaled = bitmap.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, scaled, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
