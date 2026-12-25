public typealias vDSP_Length = UInt
public typealias F = UnsafePointer<Float>; public typealias D = UnsafePointer<Double>
public func vDSP_svesq(_ a: F, _ s: Int, _ o: UnsafeMutablePointer<Float>, _ n: UInt) { var t: Float = 0; for i in 0..<Int(n) { t += a[i*s]*a[i*s] }; o.pointee = t }
public func vDSP_vsmul(_ a: F, _ s: Int, _ k: F, _ o: UnsafeMutablePointer<Float>, _ so: Int, _ n: UInt) { for i in 0..<Int(n) { o[i*so] = a[i*s]*k.pointee } }
public func vDSP_dotpr(_ a: F, _ s: Int, _ b: F, _ t: Int, _ o: UnsafeMutablePointer<Float>, _ n: UInt) { var x: Float = 0; for i in 0..<Int(n) { x += a[i*s]*b[i*t] }; o.pointee = x }
public func vDSP_vadd(_ a: F, _ s: Int, _ b: F, _ t: Int, _ o: UnsafeMutablePointer<Float>, _ so: Int, _ n: UInt) { for i in 0..<Int(n) { o[i*so] = a[i*s]+b[i*t] } }
public func vDSP_maxmgvD(_ a: D, _ s: Int, _ o: UnsafeMutablePointer<Double>, _ n: UInt) { var m = 0.0; for i in 0..<Int(n) { m = max(m, abs(a[i*s])) }; o.pointee = m }
public func vDSP_convD(_ a: D, _ sa: Int, _ f: D, _ sf: Int, _ o: UnsafeMutablePointer<Double>, _ so: Int, _ n: UInt, _ p: UInt) { for i in 0..<Int(n) { var t = 0.0; for j in 0..<Int(p) { t += a[(i+j)*sa]*f[j*sf] }; o[i*so] = t } }
public struct CBLAS_ORDER: Sendable { }
public let CblasRowMajor = CBLAS_ORDER()
public enum CBLAS_TRANSPOSE: Sendable { case n, t }
public let CblasNoTrans = CBLAS_TRANSPOSE.n, CblasTrans = CBLAS_TRANSPOSE.t
public func cblas_dgemm<I: BinaryInteger>(_ o: CBLAS_ORDER, _ ta: CBLAS_TRANSPOSE, _ tb: CBLAS_TRANSPOSE, _ m: I, _ n: I, _ k: I, _ al: Double, _ a: D?, _ la: I, _ b: D?, _ lb: I, _ be: Double, _ c: UnsafeMutablePointer<Double>?, _ lc: I) {
  for i in 0..<Int(m) { for j in 0..<Int(n) { var t = 0.0; for l in 0..<Int(k) { t += (ta == .n ? a![i*Int(la)+l] : a![l*Int(la)+i]) * (tb == .n ? b![l*Int(lb)+j] : b![j*Int(lb)+l]) }; c![i*Int(lc)+j] = al*t + be*c![i*Int(lc)+j] } } }
public typealias __CLPK_integer = Int32
public func dsyev_(_ j: UnsafeMutablePointer<Int8>, _ u: UnsafeMutablePointer<Int8>, _ n: UnsafeMutablePointer<Int32>, _ a: UnsafeMutablePointer<Double>, _ l: UnsafeMutablePointer<Int32>, _ w: UnsafeMutablePointer<Double>, _ k: UnsafeMutablePointer<Double>, _ lw: UnsafeMutablePointer<Int32>, _ i: UnsafeMutablePointer<Int32>) { fatalError("no LAPACK here") }
