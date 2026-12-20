#!/usr/bin/env python3
# Exercise production title/symbol appearance resolver using minimal UIKit stubs.
from pathlib import Path
import subprocess,tempfile,importlib.util
root=Path(__file__).resolve().parents[1]
s=(root/'Side.A/Side.A/DesignTokens.swift').read_text()
detail=(root/'Side.A/Side.A/Views/AlbumDetailView.swift').read_text()
bars=(root/'Side.A/Side.A/Components/PlayerBars.swift').read_text()
spec=importlib.util.spec_from_file_location('blocks',Path(__file__).with_name('check-crate-motion.py'));blocks=importlib.util.module_from_spec(spec);spec.loader.exec_module(blocks)
resolver=blocks.block(s,'private final class OpacityStateGlassButton:').replace('private final class','final class',1)
assert 'var dimsContentWithOpacity = false' in s
assert 'dimsContentWithOpacity: dimsContentWithOpacity' in s
assert 'dimsContentWithOpacity: true' in detail[detail.index('private struct DetailPlaybackGlassButton:'):]
button = blocks.block(detail, 'private struct DetailPlaybackGlassButton:')
assert 'let disabled = autoplayPending || feedback.target != nil' in button
assert '.disabled(disabled)' in button
assert '.onTapGesture { if !disabled { action() } }' in button, 'fallback taps must respect the same lock'
assert detail.count("autoplayPending: autoplayPending") == 2, "cover and waveform must receive the same lock"
assert "playbackDisabled: autoplayPending" in detail and "disabled: playbackDisabled, action: toggle" in bars
assert ".disabled(disabled || feedback.target != nil)" in bars and ".opacity(disabled ? 0.35 : 1)" in bars
assert 'dimsContentWithOpacity' not in bars
assert 'matchesCaptionState' not in s and 'resolvedCaptionInk' not in s
assert resolver.index('super.layoutSubviews()') < resolver.index('guard dimsContentWithOpacity')
assert 'titleLabel.alpha = alpha' in resolver and 'imageView.alpha = alpha' in resolver
assert '.withAlphaComponent(' not in resolver and '*=' not in resolver
assert 'attributes.foregroundColor = color' in s, 'UIKit disabled gray must be overridden only for opt-in'
assert 'if button.isEnabled != enabled { button.isEnabled = enabled }' in s, 'native disabled/accessibility semantics remain intact'
assert '.opacity(dimsContentWithOpacity && !enabled ? CaptionedGlassChrome.disabledContentOpacity : 1)' in s
swift=r'''
import Foundation
class UIColor: NSObject {
 let value: String
 init(_ value: String) { self.value = value }
 override func isEqual(_ object: Any?) -> Bool { (object as? UIColor)?.value == value }
}
class UIImage {
 enum RenderingMode { case alwaysOriginal }
 let ink: UIColor
 init(_ ink: UIColor) { self.ink = ink }
 func withTintColor(_ ink: UIColor, renderingMode: RenderingMode) -> UIImage { UIImage(ink) }
}
extension NSAttributedString.Key { static let foregroundColor = NSAttributedString.Key("foregroundColor") }
class UILabel {
 var attributedText: NSAttributedString?
 var textColor: UIColor? = UIColor("normal-album-ink")
 var alpha: Double = 1
}
class UIImageView { var image: UIImage?; var alpha: Double = 1 }
class UIButton {
 var isEnabled = true
 struct Configuration { var image: UIImage? }
 var configuration: Configuration?
 var titleLabel: UILabel? = UILabel()
 var imageView: UIImageView? = UIImageView()
 var tintColor: UIColor? = UIColor("theme")
 func layoutSubviews() {}
}
''' + blocks.block(s,'enum CaptionedGlassChrome') + '\n' + resolver + r'''
let button = OpacityStateGlassButton()
let source = UIImage(UIColor("original-album-ink"))
button.configuration = .init(image: source)
button.imageView!.image = source
button.isEnabled = false
button.titleLabel!.textColor = UIColor("UIKit-gray")
button.titleLabel!.alpha = 0.43
button.layoutSubviews()
precondition(button.imageView!.image === source && button.titleLabel!.alpha == 0.43,
             "Other controls must not opt in implicitly")
button.dimsContentWithOpacity = true
button.contentInk = UIColor("original-album-ink")
for symbol in ["play", "pause", "play"] {
    let symbolImage = UIImage(UIColor("original-album-ink"))
    button.configuration = .init(image: symbolImage)
    button.imageView!.image = symbolImage
    button.isEnabled = false
    button.titleLabel!.attributedText = NSAttributedString(string: symbol, attributes: [.foregroundColor: UIColor("UIKit-disabled-gray")])
    for _ in 0..<4 {
        button.layoutSubviews()
        precondition(button.titleLabel!.textColor!.value == "original-album-ink")
        let titleInk = button.titleLabel!.attributedText!.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! UIColor
        precondition(titleInk.value == "original-album-ink", "disabled must never substitute a gray foreground")
        precondition(button.imageView!.image!.ink.value == "original-album-ink")
        precondition(button.imageView!.alpha == 0.35 && button.titleLabel!.alpha == 0.35,
                     "one shared absolute alpha, never double-dim")
    }
    button.isEnabled = true
    button.layoutSubviews()
    precondition(button.imageView!.alpha == 1 && button.titleLabel!.alpha == 1)
    precondition(button.imageView!.image!.ink.value == "original-album-ink")
}
button.contentInk = UIColor("new-theme-ink")
button.isEnabled = false
button.layoutSubviews()
precondition(button.imageView!.image!.ink.value == "new-theme-ink" && button.titleLabel!.textColor!.value == "new-theme-ink")
precondition(button.imageView!.alpha == 0.35 && button.titleLabel!.alpha == 0.35)
print("PASS: detail-only original-ink play/pause, shared alpha 0.35/1, no cumulative dim, theme/image updates and unchanged other buttons")
'''
with tempfile.TemporaryDirectory(prefix='detail-disabled-symbol-') as temp:
 p=Path(temp);(p/'main.swift').write_text(swift)
 subprocess.run(['swiftc',str(p/'main.swift'),'-o',str(p/'check')],check=True)
 subprocess.run([str(p/'check')],check=True)
