import CoreImage
import CoreImage.CIFilterBuiltins

class MediaFilters {
    /// Applies a custom filter to a CIImage
    static func applyFilter(to image: CIImage, filterName: String?) -> CIImage {
        guard let filterName = filterName else { return image }
        
        switch filterName {
        case "bw":
            let filter = CIFilter.photoEffectMono()
            filter.inputImage = image
            return filter.outputImage ?? image
            
        case "vintage":
            let filter = CIFilter.photoEffectTransfer()
            filter.inputImage = image
            return filter.outputImage ?? image
            
        case "bright_pink":
            // 1. Boost brightness and contrast slightly
            let colorControl = CIFilter.colorControls()
            colorControl.inputImage = image
            colorControl.brightness = 0.05
            colorControl.saturation = 1.15
            colorControl.contrast = 1.05
            
            guard let enhancedImage = colorControl.outputImage else { return image }
            
            // 2. Apply pinkish/rosy tint using CIColorMatrix
            // We boost Red and Blue channels slightly
            let matrixFilter = CIFilter.colorMatrix()
            matrixFilter.inputImage = enhancedImage
            matrixFilter.rVector = CIVector(x: 1.1, y: 0, z: 0, w: 0)
            matrixFilter.gVector = CIVector(x: 0, y: 1.0, z: 0, w: 0)
            matrixFilter.bVector = CIVector(x: 0, y: 0, z: 1.1, w: 0)
            matrixFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            // Optional bias
            matrixFilter.biasVector = CIVector(x: 0.02, y: 0.0, z: 0.02, w: 0)
            
            return matrixFilter.outputImage ?? enhancedImage
            
        default:
            return image
        }
    }
}
import Foundation
import UIKit
import CoreImage

extension MediaFilters {
    
    static func createColorCubeData(from lutImage: UIImage, dimension: Int) -> Data? {
        guard let cgImage = lutImage.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height

        let columnNum = width / dimension
        
        // A cube of N levels per channel holds N^3 colours, so 64 levels need exactly 512 x 512.
        guard width == height, width * height == dimension * dimension * dimension else { return nil }
        
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        let dataSize = width * height * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: dataSize)
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &pixels,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo) else { return nil }
        
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        
        var cubeData = [Float](repeating: 0, count: dimension * dimension * dimension * 4)
        var offset = 0
        
        for z in 0..<dimension {
            let row = z / columnNum
            let col = z % columnNum
            for y in 0..<dimension {
                for x in 0..<dimension {
                    let dataOffset = (row * dimension + y) * width * 4 + (col * dimension + x) * 4
                    let r = Float(pixels[dataOffset]) / 255.0
                    let g = Float(pixels[dataOffset + 1]) / 255.0
                    let b = Float(pixels[dataOffset + 2]) / 255.0
                    let a = Float(pixels[dataOffset + 3]) / 255.0
                    
                    cubeData[offset] = r
                    cubeData[offset + 1] = g
                    cubeData[offset + 2] = b
                    cubeData[offset + 3] = a
                    offset += 4
                }
            }
        }
        
        return cubeData.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static let lutDimension = 64
    private static var cachedCubes: [String: Data] = [:]
    private static let cacheLock = NSLock()

    /// Loads the cube data for a LUT image, decoding it only once per URI.
    ///
    /// Call this once before processing, not per frame: it can hit the network, and a LUT
    /// that can't be loaded has to fail the operation instead of being skipped.
    static func loadLUT(_ lutUri: String) throws -> Data {
        cacheLock.lock()
        let cached = cachedCubes[lutUri]
        cacheLock.unlock()
        if let cached { return cached }

        // A file URI should be percent-encoded, but accept a raw path after file:// as well.
        let rawPath = lutUri.replacingOccurrences(of: "file://", with: "")
        let url = FileManager.default.fileExists(atPath: rawPath)
            ? URL(fileURLWithPath: rawPath) : MediaUtils.resolveURL(from: lutUri)
        let fileData: Data
        do {
            fileData = try Data(contentsOf: url)
        } catch {
            throw MediaToolkitError.invalidInput("Cannot load LUT: \(lutUri) (\(error.localizedDescription))")
        }
        guard let lutImage = UIImage(data: fileData) else {
            throw MediaToolkitError.invalidInput("LUT is not a readable image: \(lutUri)")
        }
        guard let cube = createColorCubeData(from: lutImage, dimension: lutDimension) else {
            throw MediaToolkitError.invalidInput("LUT must be a 512x512 image: \(lutUri)")
        }

        cacheLock.lock()
        cachedCubes[lutUri] = cube
        cacheLock.unlock()
        return cube
    }

    static func applyLUT(to image: CIImage, cube: Data) -> CIImage {
        // CIFilter is mutable and not thread-safe, so sharing one between frames of
        // concurrent exports could return another export's frame.
        guard let filter = CIFilter(name: "CIColorCube") else { return image }
        filter.setValue(lutDimension, forKey: "inputCubeDimension")
        filter.setValue(cube, forKey: "inputCubeData")
        
        // The LUT is defined on sRGB values while Core Image works in linear light,
        // so every frame needs the conversion on both sides of the cube.
        let toSRGB = CIFilter(name: "CILinearToSRGBToneCurve")
        toSRGB?.setValue(image, forKey: kCIInputImageKey)
        let srgbImage = toSRGB?.outputImage ?? image
        
        filter.setValue(srgbImage, forKey: kCIInputImageKey)
        let filteredImage = filter.outputImage ?? srgbImage
        
        let toLinear = CIFilter(name: "CISRGBToneCurveToLinear")
        toLinear?.setValue(filteredImage, forKey: kCIInputImageKey)
        
        return toLinear?.outputImage ?? filteredImage
    }
}
