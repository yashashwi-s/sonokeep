@_exported import Foundation
public func autoreleasepool<T>(invoking b: () throws -> T) rethrows -> T { try b() }
public final class CGImage: @unchecked Sendable {}
public final class CGColor: @unchecked Sendable {}
public struct CGColorSpace { public static let sRGB = 0; public init?(name: Int) { return nil } }
public enum CGImageAlphaInfo: UInt32 { case premultipliedLast = 1 }
public struct CGBitmapInfo { public let rawValue: UInt32; public static let byteOrder32Big = CGBitmapInfo(rawValue: 0) }
public enum CGBlendMode { case copy }
public enum CGInterpolationQuality { case medium }
public final class CGContext { public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) { return nil }
 public var interpolationQuality = CGInterpolationQuality.medium; public var data: UnsafeMutableRawPointer?
 public func setBlendMode(_ m: CGBlendMode) {}; public func draw(_ i: CGImage, in r: CGRect) {}; public func clear(_ r: CGRect) {}; public func translateBy(x: CGFloat, y: CGFloat) {}; public func scaleBy(x: CGFloat, y: CGFloat) {} }
