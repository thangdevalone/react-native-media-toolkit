import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import UIKit
import MobileCoreServices
import UniformTypeIdentifiers

/// Handles video trim, crop, compress on iOS using AVFoundation.
/// All operations are async (AVAssetExportSession) and call back via progressHandler.
@objc
class VideoProcessor: NSObject {

  typealias ProgressHandler = (_ progress: Float) -> Void
  typealias Completion = (_ result: [String: Any]?, _ error: Error?) -> Void
  private static let maxGifTotalPixels = 40_000_000.0

  // ─── TRIM ────────────────────────────────────────────────────────────────

  @objc
  static func trimVideo(
    uri: String,
    startMs: Double,
    endMs: Double,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")
      )
      return
    }

    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    // AVAssetExportPresetPassthrough = NO re-encode.
    // Copies the compressed bitstream as-is, cuts at nearest keyframe.
    // Trim time: ~30s -> < 1s. Quality: identical (zero decode/re-encode loss).
    guard let session = AVAssetExportSession(
      asset: asset,
      presetName: AVAssetExportPresetPassthrough
    ) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session"))
      return
    }

    let start = CMTime(seconds: startMs / 1000.0, preferredTimescale: 600)
    let end   = CMTime(seconds: endMs   / 1000.0, preferredTimescale: 600)
    session.outputFileType = .mp4
    session.outputURL      = outURL
    session.timeRange      = CMTimeRange(start: start, end: end)

    pollProgress(session: session, onProgress: onProgress)

    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(videoResult(path: out, asset: asset, trimmed: (endMs - startMs)), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── TRIM + CROP (single pass) ───────────────────────────────────────────

  /// Trim to [startMs, endMs] AND crop to [x,y,w,h] in ONE encode pass.
  /// Uses CIFilter pipeline which automatically handles video rotation.
  @objc
  static func trimAndCropVideo(
    uri: String,
    startMs: Double,
    endMs: Double,
    x: Double,
    y: Double,
    width: Double,
    height: Double,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      completion(nil, MediaToolkitError.processingFailed("No video track")); return
    }

    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    // Display dimensions (rotation-corrected)
    let tfSize = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
    let fw = abs(tfSize.width), fh = abs(tfSize.height)
    let cropX = CGFloat(x) * fw, cropY = CGFloat(y) * fh
    let cropW = CGFloat(width) * fw, cropH = CGFloat(height) * fh

    NSLog("[MediaToolkit] trimAndCrop: naturalSize=%@, transform=%@, display=%.0fx%.0f, crop=(%.0f,%.0f,%.0f,%.0f)",
          NSCoder.string(for: videoTrack.naturalSize), NSCoder.string(for: videoTrack.preferredTransform),
          fw, fh, cropX, cropY, cropW, cropH)

    // ── Build AVMutableComposition ──────────────────────────────────────
    let mixComposition = AVMutableComposition()

    guard let compVideoTrack = mixComposition.addMutableTrack(
      withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create composition video track")); return
    }
    do {
      try compVideoTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: asset.duration),
        of: videoTrack, at: .zero
      )
    } catch {
      completion(nil, MediaToolkitError.processingFailed("Failed to insert video track: \(error.localizedDescription)")); return
    }
    // Preserve rotation so CIFilter handler receives display-oriented frames
    compVideoTrack.preferredTransform = videoTrack.preferredTransform

    // Copy audio track
    if let audioTrack = asset.tracks(withMediaType: .audio).first,
       let compAudioTrack = mixComposition.addMutableTrack(
         withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
       ) {
      try? compAudioTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: asset.duration),
        of: audioTrack, at: .zero
      )
    }

    // ── Video composition using CIFilter (rotation handled automatically) ──
    // sourceImage arrives already in display orientation (preferredTransform applied)
    // CIImage uses bottom-left origin; our crop coords use top-left origin
    let videoComp = AVMutableVideoComposition(asset: mixComposition, applyingCIFiltersWithHandler: { request in
      let ciRect = CGRect(
        x: cropX,
        y: fh - cropY - cropH,   // flip Y: top-left → bottom-left origin
        width: cropW,
        height: cropH
      )
      let cropped = request.sourceImage
        .cropped(to: ciRect)
        .transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))
      request.finish(with: cropped, context: nil)
    })
    videoComp.renderSize = CGSize(width: cropW, height: cropH)
    videoComp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    videoComp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    videoComp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    // ── Export ─────────────────────────────────────────────────────────────
    guard let session = AVAssetExportSession(
      asset: mixComposition,
      presetName: AVAssetExportPresetHighestQuality
    ) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session")); return
    }

    let start = CMTime(seconds: startMs / 1000.0, preferredTimescale: 600)
    let end   = CMTime(seconds: endMs   / 1000.0, preferredTimescale: 600)
    session.outputFileType    = .mp4
    session.outputURL         = outURL
    session.videoComposition  = videoComp
    session.timeRange         = CMTimeRange(start: start, end: end)

    pollProgress(session: session, onProgress: onProgress)
    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(videoResult(path: out, asset: asset, trimmed: endMs - startMs), nil)
      default:
        NSLog("[MediaToolkit] trimAndCrop export failed: %@", session.error?.localizedDescription ?? "unknown")
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── PROCESS (Trim + Crop + Flip + Rotate) ───────────────────────────────

  @objc
  static func processVideo(
    uri: String,
    startMs: Double,
    endMs: Double,
    cropX: Double,
    cropY: Double,
    cropW: Double,
    cropH: Double,
    flip: String?,
    rotation: Double,
    lutUri: String?,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      completion(nil, MediaToolkitError.processingFailed("No video track")); return
    }

    // Load the LUT before touching the output path, so a bad LUT fails without side effects.
    var lutCube: Data?
    if let lutUri, !lutUri.isEmpty {
      do { lutCube = try MediaFilters.loadLUT(lutUri) } catch { completion(nil, error); return }
    }

    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    let mixComposition = AVMutableComposition()
    guard let compVideoTrack = mixComposition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create track")); return
    }
    try? compVideoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: asset.duration), of: videoTrack, at: .zero)
    compVideoTrack.preferredTransform = videoTrack.preferredTransform

    if let audioTrack = asset.tracks(withMediaType: .audio).first,
       let compAudioTrack = mixComposition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try? compAudioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: asset.duration), of: audioTrack, at: .zero)
    }

    let tfSize = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
    let fw = abs(tfSize.width)
    let fh = abs(tfSize.height)
    
    let isCrop = cropW > 0 && cropH > 0
    let cX = CGFloat(cropX) * fw
    let cY = CGFloat(cropY) * fh
    let cW = isCrop ? CGFloat(cropW) * fw : fw
    let cH = isCrop ? CGFloat(cropH) * fh : fh

    let isHorizontal = (flip == "horizontal")
    let isVertical = (flip == "vertical")
    let radians = CGFloat(-rotation) * .pi / 180.0
    
    var finalSize = CGRect(origin: .zero, size: CGSize(width: cW, height: cH))
        .applying(CGAffineTransform(rotationAngle: radians)).size
    finalSize.width = abs(finalSize.width)
    finalSize.height = abs(finalSize.height)

    let videoComp = AVMutableVideoComposition(asset: mixComposition, applyingCIFiltersWithHandler: { request in
      var img = request.sourceImage
      
      if isCrop {
          let ciRect = CGRect(x: cX, y: fh - cY - cH, width: cW, height: cH)
          img = img.cropped(to: ciRect).transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))
      }
      
      img = img.transformed(by: CGAffineTransform(translationX: -cW/2, y: -cH/2))
      if isHorizontal { img = img.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
      if isVertical   { img = img.transformed(by: CGAffineTransform(scaleX: 1, y: -1)) }
      if rotation != 0 { img = img.transformed(by: CGAffineTransform(rotationAngle: radians)) }
      img = img.transformed(by: CGAffineTransform(translationX: finalSize.width/2, y: finalSize.height/2))
      
      // Apply custom LUT if provided
      if let lutCube {
          img = MediaFilters.applyLUT(to: img, cube: lutCube)
      }
      
      request.finish(with: img, context: nil)
    })
    videoComp.renderSize = finalSize
    videoComp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    videoComp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    videoComp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    guard let session = AVAssetExportSession(asset: mixComposition, presetName: AVAssetExportPresetHighestQuality) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session")); return
    }

    session.outputFileType = .mp4
    session.outputURL = outURL
    session.videoComposition = videoComp
    
    if startMs > 0 || endMs > 0 {
        let start = CMTime(seconds: startMs / 1000.0, preferredTimescale: 600)
        let end   = CMTime(seconds: endMs   / 1000.0, preferredTimescale: 600)
        session.timeRange = CMTimeRange(start: start, end: end)
    }

    pollProgress(session: session, onProgress: onProgress)
    session.exportAsynchronously {
      switch session.status {
      case .completed:
        let duration = (endMs > 0 ? endMs - startMs : asset.duration.seconds * 1000)
        completion(videoResult(path: out, asset: asset, trimmed: duration), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── CROP ────────────────────────────────────────────────────────────────

  @objc
  static func cropVideo(
    uri: String,
    x: Double,
    y: Double,
    width: Double,
    height: Double,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)"))
      return
    }

    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      completion(nil, MediaToolkitError.processingFailed("No video track"))
      return
    }

    // Display dimensions (rotation-corrected)
    let tfSize = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
    let fw = abs(tfSize.width)
    let fh = abs(tfSize.height)

    let cropX  = CGFloat(x) * fw
    let cropY  = CGFloat(y) * fh
    let cropW  = CGFloat(width) * fw
    let cropH  = CGFloat(height) * fh

    NSLog("[MediaToolkit] crop: naturalSize=%@, preferredTransform=%@, display=%.0fx%.0f, crop=(%.0f,%.0f,%.0f,%.0f)",
          NSCoder.string(for: videoTrack.naturalSize), NSCoder.string(for: videoTrack.preferredTransform),
          fw, fh, cropX, cropY, cropW, cropH)

    // ── Build AVMutableComposition ──────────────────────────────────────
    let mixComposition = AVMutableComposition()

    guard let compVideoTrack = mixComposition.addMutableTrack(
      withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create composition video track"))
      return
    }
    do {
      try compVideoTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: asset.duration),
        of: videoTrack, at: .zero
      )
    } catch {
      completion(nil, MediaToolkitError.processingFailed("Failed to insert video track: \(error.localizedDescription)"))
      return
    }
    // Preserve rotation so CIFilter handler receives display-oriented frames
    compVideoTrack.preferredTransform = videoTrack.preferredTransform

    // Copy audio track
    if let audioTrack = asset.tracks(withMediaType: .audio).first,
       let compAudioTrack = mixComposition.addMutableTrack(
         withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
       ) {
      try? compAudioTrack.insertTimeRange(
        CMTimeRange(start: .zero, duration: asset.duration),
        of: audioTrack, at: .zero
      )
    }

    // ── Video composition using CIFilter (rotation handled automatically) ──
    // sourceImage arrives already in display orientation (preferredTransform applied)
    // CIImage uses bottom-left origin; our crop coords use top-left origin
    let videoComp = AVMutableVideoComposition(asset: mixComposition, applyingCIFiltersWithHandler: { request in
      let ciRect = CGRect(
        x: cropX,
        y: fh - cropY - cropH,   // flip Y: top-left → bottom-left origin
        width: cropW,
        height: cropH
      )
      let cropped = request.sourceImage
        .cropped(to: ciRect)
        .transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))
      request.finish(with: cropped, context: nil)
    })
    videoComp.renderSize = CGSize(width: cropW, height: cropH)
    videoComp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    videoComp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    videoComp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    // ── Export ─────────────────────────────────────────────────────────────
    guard let session = AVAssetExportSession(
      asset: mixComposition,
      presetName: AVAssetExportPresetHighestQuality
    ) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session"))
      return
    }

    session.outputFileType       = .mp4
    session.outputURL            = outURL
    session.videoComposition     = videoComp

    pollProgress(session: session, onProgress: onProgress)

    session.exportAsynchronously {
      switch session.status {
      case .completed:
        let durationMs = asset.duration.seconds * 1000
        completion(videoResult(path: out, asset: asset, trimmed: durationMs), nil)
      default:
        NSLog("[MediaToolkit] crop export failed: %@", session.error?.localizedDescription ?? "unknown")
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── ROTATE ──────────────────────────────────────────────────────────────

  @objc
  static func rotateVideo(
    uri: String,
    degrees: Double,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      completion(nil, MediaToolkitError.processingFailed("No video track")); return
    }
    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    let mixComposition = AVMutableComposition()
    guard let compVideoTrack = mixComposition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create track")); return
    }
    try? compVideoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: asset.duration), of: videoTrack, at: .zero)
    compVideoTrack.preferredTransform = videoTrack.preferredTransform

    if let audioTrack = asset.tracks(withMediaType: .audio).first,
       let compAudioTrack = mixComposition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try? compAudioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: asset.duration), of: audioTrack, at: .zero)
    }

    let tfSize = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
    let fw = abs(tfSize.width)
    let fh = abs(tfSize.height)
    
    // In CIImage, rotation is counter-clockwise. To match UI clockwise we negate
    let radians = CGFloat(-degrees) * .pi / 180.0
    var newSize = CGRect(origin: .zero, size: CGSize(width: fw, height: fh))
        .applying(CGAffineTransform(rotationAngle: radians)).size
    newSize.width = abs(newSize.width)
    newSize.height = abs(newSize.height)

    let videoComp = AVMutableVideoComposition(asset: mixComposition, applyingCIFiltersWithHandler: { request in
        let source = request.sourceImage
        var tx = source.transformed(by: CGAffineTransform(translationX: -fw/2, y: -fh/2))
        tx = tx.transformed(by: CGAffineTransform(rotationAngle: radians))
        tx = tx.transformed(by: CGAffineTransform(translationX: newSize.width/2, y: newSize.height/2))
        request.finish(with: tx, context: nil)
    })
    videoComp.renderSize = newSize
    videoComp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    videoComp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    videoComp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    guard let session = AVAssetExportSession(asset: mixComposition, presetName: AVAssetExportPresetHighestQuality) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session")); return
    }
    session.outputFileType = .mp4
    session.outputURL = outURL
    session.videoComposition = videoComp
    pollProgress(session: session, onProgress: onProgress)
    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(videoResult(path: out, asset: asset, trimmed: asset.duration.seconds * 1000), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── FLIP ────────────────────────────────────────────────────────────────

  @objc
  static func flipVideo(
    uri: String,
    direction: String,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      completion(nil, MediaToolkitError.processingFailed("No video track")); return
    }
    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    let mixComposition = AVMutableComposition()
    guard let compVideoTrack = mixComposition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create track")); return
    }
    try? compVideoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: asset.duration), of: videoTrack, at: .zero)
    compVideoTrack.preferredTransform = videoTrack.preferredTransform

    if let audioTrack = asset.tracks(withMediaType: .audio).first,
       let compAudioTrack = mixComposition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try? compAudioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: asset.duration), of: audioTrack, at: .zero)
    }

    let tfSize = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
    let fw = abs(tfSize.width)
    let fh = abs(tfSize.height)
    let isHorizontal = (direction == "horizontal")

    let videoComp = AVMutableVideoComposition(asset: mixComposition, applyingCIFiltersWithHandler: { request in
        let source = request.sourceImage
        var tx = source.transformed(by: CGAffineTransform(translationX: -fw/2, y: -fh/2))
        if isHorizontal {
            tx = tx.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
        } else {
            tx = tx.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
        }
        tx = tx.transformed(by: CGAffineTransform(translationX: fw/2, y: fh/2))
        request.finish(with: tx, context: nil)
    })
    videoComp.renderSize = CGSize(width: fw, height: fh)
    videoComp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    videoComp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    videoComp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    guard let session = AVAssetExportSession(asset: mixComposition, presetName: AVAssetExportPresetHighestQuality) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session")); return
    }
    session.outputFileType = .mp4
    session.outputURL = outURL
    session.videoComposition = videoComp
    pollProgress(session: session, onProgress: onProgress)
    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(videoResult(path: out, asset: asset, trimmed: asset.duration.seconds * 1000), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── CHANGE SPEED ────────────────────────────────────────────────────────

  @objc
  static func changeVideoSpeed(
    uri: String,
    speed: Double,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    let mixComposition = AVMutableComposition()
    let timeRange = CMTimeRange(start: .zero, duration: asset.duration)
    
    // Calculate new duration
    let originalDuration = asset.duration
    let newDuration = CMTimeMultiplyByFloat64(originalDuration, multiplier: 1.0 / speed)

    if let videoTrack = asset.tracks(withMediaType: .video).first,
       let compVideoTrack = mixComposition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try? compVideoTrack.insertTimeRange(timeRange, of: videoTrack, at: .zero)
      compVideoTrack.preferredTransform = videoTrack.preferredTransform
      compVideoTrack.scaleTimeRange(timeRange, toDuration: newDuration)
    }

    if let audioTrack = asset.tracks(withMediaType: .audio).first,
       let compAudioTrack = mixComposition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try? compAudioTrack.insertTimeRange(timeRange, of: audioTrack, at: .zero)
      compAudioTrack.scaleTimeRange(timeRange, toDuration: newDuration)
    }

    guard let session = AVAssetExportSession(asset: mixComposition, presetName: AVAssetExportPresetHighestQuality) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session")); return
    }
    session.outputFileType = .mp4
    session.outputURL = outURL
    pollProgress(session: session, onProgress: onProgress)
    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(videoResult(path: out, asset: mixComposition, trimmed: newDuration.seconds * 1000), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── EXTRACT AUDIO ───────────────────────────────────────────────────────

  @objc
  static func extractAudio(
    uri: String,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    let out = outputPath ?? tempPath(ext: "m4a")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)

    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session")); return
    }
    session.outputFileType = .m4a
    session.outputURL = outURL
    pollProgress(session: session, onProgress: onProgress)
    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(videoResult(path: out, asset: asset, trimmed: 0, mime: "audio/m4a"), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── GENERATE PREVIEW (GIF) ──────────────────────────────────────────────

  @objc
  static func generateVideoPreview(
    uri: String,
    fps: Int,
    durationMs: Int,
    maxWidth: Int,
    quality: Int,
    outputPath: String?,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)")); return
    }
    
    let actualDuration = asset.duration.seconds * 1000.0
    let captureDuration = min(actualDuration, Double(durationMs))
    let framesToCapture = Int((captureDuration / 1000.0) * Double(fps))
    let sourceSize = videoDisplaySize(asset: asset)
    
    if framesToCapture <= 0 {
      completion(nil, MediaToolkitError.processingFailed("Video is too short")); return
    }

    let plannedSize = scaledSize(width: sourceSize.width, height: sourceSize.height, maxWidth: Double(maxWidth))
    let totalPixels = plannedSize.width * plannedSize.height * Double(framesToCapture)
    if plannedSize.width > 0, plannedSize.height > 0, totalPixels > maxGifTotalPixels {
      completion(nil, MediaToolkitError.invalidInput("GIF is too large: \(Int(plannedSize.width))x\(Int(plannedSize.height)) x \(framesToCapture) frames. Use maxWidth 320/540/720 or a shorter duration."))
      return
    }

    let out = outputPath ?? tempPath(ext: "gif")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)
    
    guard let destination = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.gif.identifier as CFString, framesToCapture, nil) else {
      completion(nil, MediaToolkitError.processingFailed("Failed to create GIF destination")); return
    }
    
    let loopProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
    CGImageDestinationSetProperties(destination, loopProperties as CFDictionary)
    
    let delayTime = 1.0 / Double(fps)
    let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delayTime]]
    
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    if maxWidth > 0 {
      gen.maximumSize = CGSize(width: CGFloat(maxWidth), height: CGFloat(maxWidth))
    }

    DispatchQueue.global(qos: .userInitiated).async {
      var outWidth = 0.0
      var outHeight = 0.0
      
      for i in 0..<framesToCapture {
        let timeMs = (Double(i) / Double(fps)) * 1000.0
        let cmTime = CMTime(seconds: timeMs / 1000.0, preferredTimescale: 600)
        
        do {
          let cgImage = try gen.copyCGImage(at: cmTime, actualTime: nil)
          // For GIF we don't strictly apply quality 0-100 to standard CGImageDestination,
          // but we can scale dimensions. We already use maximumSize on generator.
          if outWidth == 0 {
             outWidth = Double(cgImage.width)
             outHeight = Double(cgImage.height)
          }
          CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
        } catch {
          // ignore missed frames
        }
      }
      
      if CGImageDestinationFinalize(destination) {
        if outWidth == 0 || outHeight == 0,
           let source = CGImageSourceCreateWithURL(outURL as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
          outWidth = props[kCGImagePropertyPixelWidth as String] as? Double ?? outWidth
          outHeight = props[kCGImagePropertyPixelHeight as String] as? Double ?? outHeight
        }
        if outWidth == 0 || outHeight == 0 {
          let scaled = scaledSize(width: sourceSize.width, height: sourceSize.height, maxWidth: Double(maxWidth))
          outWidth = scaled.width
          outHeight = scaled.height
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: out)[.size] as? Int) ?? 0
        let result: [String: Any] = [
          "uri": "file://" + out,
          "size": fileSize,
          "width": outWidth,
          "height": outHeight,
          "duration": captureDuration,
          "mime": "image/gif"
        ]
        DispatchQueue.main.async { completion(result, nil) }
      } else {
        DispatchQueue.main.async { completion(nil, MediaToolkitError.processingFailed("Failed to finalize GIF")) }
      }
    }
  }

  // ─── COMPRESS ────────────────────────────────────────────────────────────

  static func compressVideo(
    uri: String,
    startMs: Double?,
    endMs: Double?,
    quality: String,
    bitrate: Double,
    targetSizeInMB: Double,
    minResolution: Double,
    maxWidth: Double,
    muteAudio: Bool,
    outputPath: String?,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let asset = loadAsset(uri) else {
      completion(nil, MediaToolkitError.invalidInput("Cannot load video: \(uri)"))
      return
    }

    // Trim inside the same export so the encoder only ever runs at the output
    // resolution; a separate trim would re-encode at source resolution.
    let sourceDurationSecs = asset.duration.seconds
    var trimRange: CMTimeRange? = nil
    do {
      if let range = try VideoTrimRange.resolve(startMs: startMs, endMs: endMs, durationMs: sourceDurationSecs * 1000) {
        trimRange = CMTimeRange(
          start: CMTime(seconds: range.startMs / 1000, preferredTimescale: 1_000_000),
          end: CMTime(seconds: range.endMs / 1000, preferredTimescale: 1_000_000)
        )
      }
    } catch {
      completion(nil, MediaToolkitError.invalidInput(error.localizedDescription))
      return
    }
    let out = outputPath ?? tempPath(ext: "mp4")
    let outURL = URL(fileURLWithPath: out)
    removeIfExists(outURL)
    let durationSecs = trimRange?.duration.seconds ?? sourceDurationSecs
    // Budget the trimmed range, not the whole source.
    let trimFraction = sourceDurationSecs > 0 ? durationSecs / sourceDurationSecs : 1.0

    var preset: String = AVAssetExportPresetMediumQuality
    if targetSizeInMB > 0 {
      if durationSecs > 0 {
          // --- Impossible Compression Rejection Logic ---
          let minRequiredBitrate: Double = 400_000 + (muteAudio ? 0 : 96_000)
          let minRequiredMB = (durationSecs * minRequiredBitrate) / (8.0 * 1024 * 1024)
          if targetSizeInMB < minRequiredMB {
              let reqMBStr = String(format: "%.1f", minRequiredMB)
              completion(nil, MediaToolkitError.invalidInput("Target size (\(targetSizeInMB)MB) is impossible for a \(Int(durationSecs))s video. Minimum required limit is ~\(reqMBStr)MB to prevent corruption."))
              return
          }
          var origSizeMB: Double = 0
          if let url = (asset as? AVURLAsset)?.url, url.isFileURL,
             let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
             let size = attr[.size] as? Int64 {
              origSizeMB = Double(size) / (1024.0 * 1024.0) * trimFraction
          }
          
          // A trimmed range's size is only an estimate; encode it rather than reject.
          if trimRange == nil && origSizeMB > 0 && targetSizeInMB >= origSizeMB {
              let reqMBStr = String(format: "%.1f", origSizeMB)
              completion(nil, MediaToolkitError.invalidInput("Target size (\(targetSizeInMB)MB) must be smaller than the original video size (\(reqMBStr)MB)."))
              return
          }
          
          // ----------------------------------------------

          // ── Smart Resolution + Preset Selection (consistent budget) ──────
          // Use 85% margin (same as Android) for resolution calculation.
          // iOS uses fileLengthLimit for actual size control, but the resolution
          // calculation still matters for picking the right preset tier.
          //
          // 85% margin accounts for:
          //   • ~5%  MP4 container overhead
          //   • ~10% encoder variance
          let BUDGET_MARGIN: Double = 0.85
          let TARGET_BPPPS: Double = 4.5
          let AUDIO_BITRATE: Double = 128_000

          var videoBudget = (targetSizeInMB * BUDGET_MARGIN * 1024 * 1024 * 8) / durationSecs
          if !muteAudio { videoBudget -= AUDIO_BITRATE }
          if videoBudget < 100_000 { videoBudget = 100_000 }
          
          let displaySize = videoDisplaySize(asset: asset)
          let shortEdge = CGFloat(min(displaySize.width, displaySize.height))

          let targetPixels = videoBudget / TARGET_BPPPS
          let currentPixels = Double(displaySize.width * displaySize.height)
          
          var scale = sqrt(targetPixels / currentPixels)
          if scale > 1.0 { scale = 1.0 } // Never upscale
          
          if minResolution > 0 && CGFloat(minResolution) > shortEdge {
              completion(nil, MediaToolkitError.invalidInput("minResolution (\(minResolution)p) exceeds video's actual resolution (\(Int(shortEdge))p). Cannot upscale beyond original."))
              return
          }
          
          var computedShortEdge = shortEdge * CGFloat(scale)
          
          // Calculate a safe minimum resolution floor to prevent extreme pixelation (e.g. min 33% of orig)
          let autoMinRes = max(CGFloat(240.0), shortEdge * 0.33)
          
          // Use user's minResolution if valid, otherwise use safe auto floor.
          let effectiveMinRes = minResolution > 0 ? CGFloat(minResolution) : min(autoMinRes, shortEdge)
          
          if computedShortEdge < effectiveMinRes {
              if minResolution > 0 {
                  completion(nil, MediaToolkitError.invalidInput("Conflict: To reach target size \(targetSizeInMB)MB, resolution must drop to ~\(Int(computedShortEdge))p, which violates your minResolution (\(minResolution)p). Please increase targetSize or decrease minResolution."))
                  return
              } else {
                  computedShortEdge = effectiveMinRes
              }
          }

          // Pick the most appropriate preset tier for the computed resolution.
          // Using lower thresholds (e.g. 480 instead of 540) lets fileLengthLimit
          // work within a slightly higher resolution — often better visual quality
          // than forcing a lower-res preset at higher bitrate.
          if computedShortEdge >= 1080 { preset = AVAssetExportPreset1920x1080 }
          else if computedShortEdge >= 640 { preset = AVAssetExportPreset1280x720 }
          else if computedShortEdge >= 480 { preset = AVAssetExportPreset960x540 }
          else { preset = AVAssetExportPreset640x480 }

          NSLog("[MediaToolkit] Smart Compress Plan: budget=%.0f bps, shortEdge=%dp, preset=%@", videoBudget, Int(computedShortEdge), preset)
      } else {
          preset = AVAssetExportPresetHighestQuality
      }
    } else {
      switch quality {
      case "low":    preset = AVAssetExportPresetLowQuality
      case "high":   preset = AVAssetExportPresetHighestQuality
      default:       preset = AVAssetExportPresetMediumQuality
      }
    }

    // Explicit bitrate → use AVAssetWriter pipeline
    // (AVAssetExportSession does not support custom bitrate)
    if bitrate > 0 && targetSizeInMB <= 0 {
      NSLog("[MediaToolkit] Compress with explicit bitrate: %.0f bps, maxWidth=%.0f", bitrate, maxWidth)
      compressWithBitrate(
        asset: asset,
        bitrate: Int(bitrate),
        muteAudio: muteAudio,
        maxWidth: maxWidth,
        timeRange: trimRange,
        outputURL: outURL,
        onProgress: onProgress,
        completion: completion
      )
      return
    }

    // When muteAudio is requested, build a composition that only contains the video track.
    // AVAssetExportSession will then produce a file with no audio stream.
    let exportAsset: AVAsset
    if muteAudio && !asset.tracks(withMediaType: .audio).isEmpty {
      let composition = AVMutableComposition()
      if let videoTrack = asset.tracks(withMediaType: .video).first,
         let compVideoTrack = composition.addMutableTrack(
           withMediaType: .video,
           preferredTrackID: kCMPersistentTrackID_Invalid
         ) {
        try? compVideoTrack.insertTimeRange(
          CMTimeRange(start: .zero, duration: asset.duration),
          of: videoTrack,
          at: .zero
        )
        compVideoTrack.preferredTransform = videoTrack.preferredTransform
      }
      // Deliberately NOT adding audio track → silent output
      exportAsset = composition
    } else {
      exportAsset = asset
    }

    guard let session = AVAssetExportSession(asset: exportAsset, presetName: preset) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot create export session"))
      return
    }

    session.outputFileType = .mp4
    session.outputURL      = outURL
    if let trimRange = trimRange {
      session.timeRange = trimRange
    }

    if targetSizeInMB > 0 {
        // AVAssetExportSession accepts fileLengthLimit natively — Apple adjusts
        // encoder quality internally to fit the constraint.
        var fileLimit = Int64(targetSizeInMB * 1024 * 1024 * 0.92) // 8% margin for MP4 overhead
        let sourceAsset = (asset as? AVURLAsset) ?? (exportAsset as? AVURLAsset)
        if let url = sourceAsset?.url, url.isFileURL {
            if let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attr[.size] as? Int64, size > 0 {
                // Prevent inflation: cap at original file size if it's already smaller than target
                fileLimit = min(fileLimit, Int64(Double(size) * trimFraction))
            }
        }
        session.fileLengthLimit = fileLimit
    }

    let targetMB = targetSizeInMB
    pollProgress(session: session, onProgress: onProgress)

    session.exportAsynchronously {
      switch session.status {
      case .completed:
        // Post-compression size validation
        if targetMB > 0 {
          if let attr = try? FileManager.default.attributesOfItem(atPath: out),
             let size = attr[.size] as? Int64 {
            let actualMB = Double(size) / (1024.0 * 1024.0)
            let pct = Int(actualMB / targetMB * 100)
            NSLog("[MediaToolkit] Smart Compress Result: target=%.1fMB, actual=%.2fMB (%d%%)", targetMB, actualMB, pct)
          }
        }

        // Fallback: If encoder inflates the file beyond original size,
        // revert to original to prevent making it worse. (Matches Android behavior)
        VideoCompressionFallback.restoreOriginalIfLarger(
          sourceURL: (asset as? AVURLAsset)?.url,
          outputURL: outURL,
          hasTrimRange: trimRange != nil,
          muteAudio: muteAudio
        )

        let durationMs = durationSecs * 1000
        completion(videoResult(path: out, asset: asset, trimmed: durationMs), nil)
      default:
        completion(nil, session.error ?? MediaToolkitError.processingFailed("Export failed"))
      }
    }
  }

  // ─── COMPRESS WITH EXPLICIT BITRATE (AVAssetWriter) ──────────────────────

  /// Re-encodes video at an explicit bitrate using AVAssetWriter + AVAssetReader.
  /// AVAssetExportSession only supports Apple’s built-in presets and does NOT
  /// allow custom bitrate values, so this separate pipeline is required.
  /// Audio is passed through without re-encoding (unless muted).
  private static func compressWithBitrate(
    asset: AVAsset,
    bitrate: Int,
    muteAudio: Bool,
    maxWidth: Double,
    timeRange: CMTimeRange?,
    outputURL: URL,
    onProgress: @escaping ProgressHandler,
    completion: @escaping Completion
  ) {
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      completion(nil, MediaToolkitError.processingFailed("No video track"))
      return
    }

    // ── Compute output dimensions ─────────────────────────────────────────
    // Reader delivers frames in the track’s natural coordinate space (before
    // rotation). We apply maxWidth scaling based on display dimensions, then
    // convert back to natural dimensions for the writer.
    let naturalW = videoTrack.naturalSize.width
    let naturalH = videoTrack.naturalSize.height
    let displaySize = videoDisplaySize(asset: asset)

    var scale: CGFloat = 1.0
    if maxWidth > 0 && displaySize.width > maxWidth {
      scale = CGFloat(maxWidth / displaySize.width)
    }
    var outW = Int(naturalW * scale)
    var outH = Int(naturalH * scale)
    // H.264 requires even dimensions
    if outW % 2 != 0 { outW -= 1 }
    if outH % 2 != 0 { outH -= 1 }

    guard outW > 0 && outH > 0 else {
      completion(nil, MediaToolkitError.processingFailed("Invalid output dimensions"))
      return
    }

    let needsResize = (outW != Int(naturalW) || outH != Int(naturalH))

    NSLog("[MediaToolkit] compressWithBitrate: bitrate=%d, natural=%.0fx%.0f, output=%dx%d, resize=%d",
          bitrate, naturalW, naturalH, outW, outH, needsResize ? 1 : 0)

    // ── Reader setup ──────────────────────────────────────────────────────
    let reader: AVAssetReader
    do {
      reader = try AVAssetReader(asset: asset)
    } catch {
      completion(nil, MediaToolkitError.processingFailed("Cannot create asset reader: \(error.localizedDescription)"))
      return
    }
    if let timeRange = timeRange {
      reader.timeRange = timeRange
    }

    // The output is 8-bit H.264, which can't carry HDR. Ask the decoder for BT.709
    // frames so HDR (HLG/PQ) sources are converted to SDR instead of being
    // squeezed into 8 bits with their BT.2020 tags (washed-out colours).
    let sdrColorProperties: [String: Any] = [
      AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
      AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
      AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]
    let videoReaderOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
      AVVideoColorPropertiesKey: sdrColorProperties,
    ])
    videoReaderOutput.alwaysCopiesSampleData = false
    guard reader.canAdd(videoReaderOutput) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot add video reader output"))
      return
    }
    reader.add(videoReaderOutput)

    // Audio reader (passthrough — nil settings = compressed samples)
    var audioReaderOutput: AVAssetReaderTrackOutput?
    if !muteAudio, let audioTrack = asset.tracks(withMediaType: .audio).first {
      let aOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
      aOutput.alwaysCopiesSampleData = false
      guard reader.canAdd(aOutput) else {
        completion(nil, MediaToolkitError.processingFailed("Cannot add audio reader output"))
        return
      }
      reader.add(aOutput)
      audioReaderOutput = aOutput
    }

    // ── Writer setup ──────────────────────────────────────────────────────
    let writer: AVAssetWriter
    do {
      writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    } catch {
      completion(nil, MediaToolkitError.processingFailed("Cannot create asset writer: \(error.localizedDescription)"))
      return
    }

    let videoSettings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: outW,
      AVVideoHeightKey: outH,
      AVVideoColorPropertiesKey: sdrColorProperties,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: bitrate,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
      ]
    ]
    let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    videoWriterInput.expectsMediaDataInRealTime = false
    // Preserve rotation metadata so players display the video correctly
    videoWriterInput.transform = videoTrack.preferredTransform
    guard writer.canAdd(videoWriterInput) else {
      completion(nil, MediaToolkitError.processingFailed("Cannot add video writer input"))
      return
    }
    writer.add(videoWriterInput)

    // Pixel buffer adaptor + CIContext for resize path
    var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    var ciContext: CIContext?
    if needsResize {
      let adaptorAttrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: outW,
        kCVPixelBufferHeightKey as String: outH,
      ]
      pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: videoWriterInput,
        sourcePixelBufferAttributes: adaptorAttrs
      )
      ciContext = CIContext(options: [.cacheIntermediates: false])
    }

    // Audio writer (passthrough — nil settings = copy compressed stream)
    var audioWriterInput: AVAssetWriterInput?
    if let audioReaderOutput = audioReaderOutput {
      // Passthrough to .mp4 needs the source format as a hint; without one canAdd
      // is always false. Fail rather than return a video that lost its audio.
      let audioFormat = audioReaderOutput.track.formatDescriptions.first.map { $0 as! CMFormatDescription }
      let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
      aInput.expectsMediaDataInRealTime = false
      guard writer.canAdd(aInput) else {
        completion(nil, MediaToolkitError.processingFailed("Cannot add audio writer input"))
        return
      }
      writer.add(aInput)
      audioWriterInput = aInput
    }

    // ── Start processing ──────────────────────────────────────────────────
    guard reader.startReading() else {
      completion(nil, reader.error ?? MediaToolkitError.processingFailed("Cannot start reading"))
      return
    }
    guard writer.startWriting() else {
      completion(nil, writer.error ?? MediaToolkitError.processingFailed("Cannot start writing"))
      return
    }
    writer.startSession(atSourceTime: timeRange?.start ?? .zero)

    let totalDuration = max(timeRange?.duration.seconds ?? asset.duration.seconds, 0.001)
    let group = DispatchGroup()
    let videoQueue = DispatchQueue(label: "com.mediatoolkit.compress.video")
    let audioQueue = DispatchQueue(label: "com.mediatoolkit.compress.audio")

    let rangeStart = timeRange?.start ?? .zero
    var lastReportedProgress: Float = -1.0
    var videoError: Error?
    var videoFinished = false
    let finishVideo: () -> Void = {
      guard !videoFinished else { return }
      videoFinished = true
      videoWriterInput.markAsFinished()
      group.leave()
    }

    // ── Video samples ─────────────────────────────────────────────────────
    group.enter()
    videoWriterInput.requestMediaDataWhenReady(on: videoQueue) {
      while videoWriterInput.isReadyForMoreMediaData {
        // Drain per frame: this loop can run for hundreds of frames before the
        // input stops being ready (e.g. 4K60 scaled down to 720p), and without
        // a pool every decoded source frame stays alive until the block
        // returns, exhausting memory.
        let keepWriting = autoreleasepool { () -> Bool in
          if writer.status != .writing {
            reader.cancelReading()
            finishVideo()
            return false
          }
          guard reader.status == .reading else {
            finishVideo()
            return false
          }
          guard let sampleBuffer = videoReaderOutput.copyNextSampleBuffer() else {
            if reader.status == .failed {
              reader.cancelReading()
            }
            finishVideo()
            return false
          }

          let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
          // pts is in source time; the reader's timeRange may start later than 0.
          let progress = Float(CMTimeSubtract(pts, rangeStart).seconds / totalDuration)
          if progress - lastReportedProgress >= 0.01 || lastReportedProgress < 0 {
            lastReportedProgress = progress
            let clamped = min(progress, 0.95)
            DispatchQueue.main.async { onProgress(clamped) }
          }

          let appendSuccess: Bool
          if needsResize,
             let adaptor = pixelBufferAdaptor,
             let ctx = ciContext,
             let srcBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            // Scale via CIImage (GPU-accelerated)
            let ciImage = CIImage(cvPixelBuffer: srcBuffer)
            let scaleX = CGFloat(outW) / CGFloat(CVPixelBufferGetWidth(srcBuffer))
            let scaleY = CGFloat(outH) / CGFloat(CVPixelBufferGetHeight(srcBuffer))
            let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

            // Fail instead of dropping the frame: a skipped frame leaves a gap in
            // an export that would still report success.
            var destBuffer: CVPixelBuffer?
            let status = adaptor.pixelBufferPool.map {
              CVPixelBufferPoolCreatePixelBuffer(nil, $0, &destBuffer)
            } ?? kCVReturnInvalidArgument
            guard status == kCVReturnSuccess, let dest = destBuffer else {
              NSLog("[MediaToolkit] compressWithBitrate: no pixel buffer for resize (CVReturn %d)", status)
              videoError = MediaToolkitError.processingFailed("Cannot allocate pixel buffer for resize (CVReturn \(status))")
              reader.cancelReading()
              finishVideo()
              return false
            }
            ctx.render(scaled, to: dest)
            appendSuccess = adaptor.append(dest, withPresentationTime: pts)
          } else {
            appendSuccess = videoWriterInput.append(sampleBuffer)
          }

          if !appendSuccess {
            reader.cancelReading()
            finishVideo()
            return false
          }
          return true
        }
        if !keepWriting { return }
      }

      if writer.status != .writing {
        reader.cancelReading()
        finishVideo()
        return
      }
    }

    // ── Audio samples (passthrough) ───────────────────────────────────────
    if let audioInput = audioWriterInput, let audioOutput = audioReaderOutput {
      var audioFinished = false
      let finishAudio: () -> Void = {
        guard !audioFinished else { return }
        audioFinished = true
        audioInput.markAsFinished()
        group.leave()
      }

      group.enter()
      audioInput.requestMediaDataWhenReady(on: audioQueue) {
        while audioInput.isReadyForMoreMediaData {
          // Drain per sample, same as the video loop.
          let keepWriting = autoreleasepool { () -> Bool in
            if writer.status != .writing {
              reader.cancelReading()
              finishAudio()
              return false
            }
            guard reader.status == .reading else {
              finishAudio()
              return false
            }
            guard let sampleBuffer = audioOutput.copyNextSampleBuffer() else {
              if reader.status == .failed {
                reader.cancelReading()
              }
              finishAudio()
              return false
            }
            if !audioInput.append(sampleBuffer) {
              reader.cancelReading()
              finishAudio()
              return false
            }
            return true
          }
          if !keepWriting { return }
        }

        if writer.status != .writing {
          reader.cancelReading()
          finishAudio()
          return
        }
      }
    }

    // ── Finalize ──────────────────────────────────────────────────────────
    group.notify(queue: .global(qos: .userInitiated)) {
      if let videoError = videoError {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: outputURL)
        completion(nil, videoError)
        return
      }

      if reader.status == .failed {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: outputURL)
        completion(nil, reader.error ?? MediaToolkitError.processingFailed("Reader failed during compression"))
        return
      }

      if writer.status == .failed {
        try? FileManager.default.removeItem(at: outputURL)
        completion(nil, writer.error ?? MediaToolkitError.processingFailed("Writer failed during compression"))
        return
      }

      if writer.status == .cancelled || reader.status == .cancelled {
        try? FileManager.default.removeItem(at: outputURL)
        let err = writer.error ?? reader.error ?? MediaToolkitError.processingFailed("Compression cancelled")
        completion(nil, err)
        return
      }

      writer.finishWriting {
        if writer.status == .completed && reader.status != .failed {
          DispatchQueue.main.async { onProgress(1.0) }

          let outPath = outputURL.path

          // Anti-inflation fallback: if output is larger than original, revert.
          // (Matches AVAssetExportSession path and Android behavior)
          VideoCompressionFallback.restoreOriginalIfLarger(
            sourceURL: (asset as? AVURLAsset)?.url,
            outputURL: outputURL,
            hasTrimRange: timeRange != nil,
            muteAudio: muteAudio
          )

          let durationMs = (timeRange?.duration ?? asset.duration).seconds * 1000
          completion(videoResult(path: outPath, asset: asset, trimmed: durationMs), nil)
        } else {
          try? FileManager.default.removeItem(at: outputURL)
          let err = writer.error ?? reader.error ?? MediaToolkitError.processingFailed("Export failed")
          completion(nil, err)
        }
      }
    }
  }

  // ─── CONCAT (passthrough, no re-encode) ──────────────────────────────────

  /// Concatenate multiple local video files into a single .mov using
  /// AVFoundation's passthrough export. AVMutableComposition can carry
  /// multiple SampleDescription entries per track, so this handles
  /// HEVC parameter-set mismatches across iOS-recorded clips that the
  /// FFmpeg `concat` demuxer can't.
  @objc
  static func concatVideos(
    clipPaths: [String],
    outputPath: String,
    completion: @escaping (_ durationSec: Double, _ error: Error?) -> Void
  ) {
    if clipPaths.isEmpty {
      completion(0, MediaToolkitError.invalidInput("concatVideos: clipPaths is empty"))
      return
    }

    let composition = AVMutableComposition()
    guard let compVideoTrack = composition.addMutableTrack(
      withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      completion(0, MediaToolkitError.processingFailed("Cannot create composition video track"))
      return
    }
    let compAudioTrack = composition.addMutableTrack(
      withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
    )

    var cumulative = CMTime.zero
    var firstVideoTransform: CGAffineTransform?

    for path in clipPaths {
      let asset: AVAsset
      if path.hasPrefix("ph://") {
        guard let loaded = MediaUtils.loadAVAsset(from: path) else {
          completion(0, MediaToolkitError.invalidInput("concatVideos: cannot load PhotoKit asset: \(path)"))
          return
        }
        asset = loaded
      } else {
        let fileUrl = MediaUtils.resolveURL(from: path)
        let diskPath = MediaUtils.resolveFilePath(from: path)
        if !FileManager.default.fileExists(atPath: diskPath) {
          completion(0, MediaToolkitError.invalidInput("concatVideos: file not found: \(path)"))
          return
        }
        asset = AVURLAsset(url: fileUrl)
      }

      guard let videoAssetTrack = asset.tracks(withMediaType: .video).first else {
        completion(0, MediaToolkitError.processingFailed("concatVideos: no video track in: \(path)"))
        return
      }
      // Use the video track's own duration, not the container duration, to avoid
      // A/V drift caused by moov-atom length mismatches or trailing container padding.
      let trackDuration = videoAssetTrack.timeRange.duration
      if trackDuration == .invalid || trackDuration.seconds <= 0 {
        completion(0, MediaToolkitError.invalidInput("concatVideos: invalid/empty duration: \(path)"))
        return
      }

      do {
        try compVideoTrack.insertTimeRange(
          CMTimeRange(start: .zero, duration: trackDuration),
          of: videoAssetTrack,
          at: cumulative
        )
      } catch {
        completion(0, MediaToolkitError.processingFailed(
          "concatVideos: failed to insert video for \(path): \(error.localizedDescription)"))
        return
      }

      if firstVideoTransform == nil {
        firstVideoTransform = videoAssetTrack.preferredTransform
        compVideoTrack.preferredTransform = videoAssetTrack.preferredTransform
      }

      // Audio is optional — silently skip clips that have no audio track.
      if let audioAssetTrack = asset.tracks(withMediaType: .audio).first,
         let compAudioTrack = compAudioTrack {
        // Clamp audio to the video trackDuration so audio that extends past
        // the visible video (longer audio extent, container padding) cannot
        // overlap the next clip — cumulative only advances by trackDuration.
        let audioDuration = audioAssetTrack.timeRange.duration
        let clampedAudio = CMTimeMinimum(audioDuration, trackDuration)
        do {
          try compAudioTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: clampedAudio),
            of: audioAssetTrack,
            at: cumulative
          )
        } catch {
          NSLog("[MediaToolkit] concatVideos: skipping audio for %@: %@",
                path, error.localizedDescription)
        }
      }

      cumulative = CMTimeAdd(cumulative, trackDuration)
    }

    let outURL = URL(fileURLWithPath: outputPath)
    try? FileManager.default.createDirectory(
      at: outURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    removeIfExists(outURL)

    guard let session = AVAssetExportSession(
      asset: composition,
      presetName: AVAssetExportPresetPassthrough
    ) else {
      completion(0, MediaToolkitError.processingFailed("Cannot create passthrough export session"))
      return
    }
    session.outputURL = outURL
    session.outputFileType = .mov
    session.shouldOptimizeForNetworkUse = true

    session.exportAsynchronously {
      switch session.status {
      case .completed:
        completion(composition.duration.seconds, nil)
      default:
        let err = session.error ?? MediaToolkitError.processingFailed(
          "concatVideos: export failed (\(session.status.rawValue))")
        completion(0, err)
      }
    }
  }

  // ─── Helpers ─────────────────────────────────────────────────────────────

  private static func loadAsset(_ uri: String) -> AVAsset? {
    return MediaUtils.loadAVAsset(from: uri)
  }

  private static func pollProgress(session: AVAssetExportSession, onProgress: @escaping ProgressHandler) {
    // AVAssetExportSession.progress is unreliable — often jumps 0→0→...→1.
    // Strategy: blend real progress with a time-based smooth estimate.
    // - Cap estimated progress at 0.92 so we always have room for the real 1.0
    // - Use 80% weight on time-based smooth curve, 20% on real session.progress
    //   (session.progress is kept in the mix so if it IS accurate we follow it)
    let startTime = Date()
    // Optimistic estimate: most operations finish within 8s for typical clips.
    // For longer exports the estimated curve just plateaus near 0.92 which is fine.
    let estimatedDuration: TimeInterval = 8.0

    let timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { t in
      switch session.status {
      case .completed:
        onProgress(1.0)
        t.invalidate()

      case .failed, .cancelled:
        t.invalidate()

      case .exporting, .waiting:
        let elapsed = Date().timeIntervalSince(startTime)
        // Smooth easing curve: fast start, slows near end — never reaches 1.0
        let timeFraction = min(elapsed / estimatedDuration, 1.0)
        let smoothEstimate = Float(1.0 - pow(1.0 - timeFraction, 2.5)) * 0.92

        // Blend: 80% smooth time estimate + 20% real session progress
        let real = session.progress  // 0.0–1.0 from AVFoundation
        let blended = smoothEstimate * 0.8 + real * 0.2

        // Always move forward, never go backward, cap at 0.95 before completion
        onProgress(min(blended, 0.95))

      default:
        break
      }
    }
    RunLoop.main.add(timer, forMode: .common)
  }

  static func tempPath(ext: String) -> String {
    let name = UUID().uuidString + "." + ext
    return (NSTemporaryDirectory() as NSString).appendingPathComponent(name)
  }

  private static func removeIfExists(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
  }

  private static func videoResult(path: String, asset: AVAsset, trimmed: Double, mime: String? = nil) -> [String: Any] {
    // Read file size WITHOUT loading entire file into memory
    let fileSize: Int
    if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
       let size = attrs[.size] as? Int {
      fileSize = size
    } else {
      fileSize = 0
    }

    let outAsset = AVURLAsset(url: URL(fileURLWithPath: path))
    var w = 0; var h = 0

    if let track = outAsset.tracks(withMediaType: .video).first {
      let ns = track.naturalSize.applying(track.preferredTransform)
      w = Int(abs(ns.width))
      h = Int(abs(ns.height))
    } else if let track = asset.tracks(withMediaType: .video).first {
      let ns = track.naturalSize.applying(track.preferredTransform)
      w = Int(abs(ns.width))
      h = Int(abs(ns.height))
    }

    // Read ACTUAL duration from the output file (not the trim range parameter)
    let actualDurationMs = Int(outAsset.duration.seconds * 1000)

    return [
      "uri":      "file://" + path,
      "size":     fileSize,
      "width":    w,
      "height":   h,
      "duration": actualDurationMs,
      "mime":     mime ?? "video/mp4",
    ]
  }

  private static func videoDisplaySize(asset: AVAsset) -> (width: Double, height: Double) {
    guard let track = asset.tracks(withMediaType: .video).first else {
      return (0, 0)
    }
    let size = track.naturalSize.applying(track.preferredTransform)
    return (Double(abs(size.width)), Double(abs(size.height)))
  }

  private static func scaledSize(width: Double, height: Double, maxWidth: Double) -> (width: Double, height: Double) {
    guard width > 0, height > 0 else {
      return (0, 0)
    }
    guard maxWidth > 0, width > maxWidth else {
      return (width.rounded(), height.rounded())
    }
    let scale = maxWidth / width
    return (maxWidth.rounded(), (height * scale).rounded())
  }
}
