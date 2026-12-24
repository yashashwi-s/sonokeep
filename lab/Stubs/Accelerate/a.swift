public typealias vDSP_Length = UInt
public typealias vDSP_Stride = Int
public func vDSP_svesq(_ a: UnsafePointer<Float>, _ s: Int, _ o: UnsafeMutablePointer<Float>, _ n: UInt) { var t: Float = 0; for i in 0..<Int(n) { t += a[i*s]*a[i*s] }; o.pointee = t }
public func vDSP_vsmul(_ a: UnsafePointer<Float>, _ s: Int, _ k: UnsafePointer<Float>, _ o: UnsafeMutablePointer<Float>, _ os: Int, _ n: UInt) { let q = k.pointee; for i in 0..<Int(n) { o[i*os] = a[i*s]*q } }
public func vDSP_dotpr(_ a: UnsafePointer<Float>, _ s: Int, _ b: UnsafePointer<Float>, _ bs: Int, _ o: UnsafeMutablePointer<Float>, _ n: UInt) { var t: Float = 0; for i in 0..<Int(n) { t += a[i*s]*b[i*bs] }; o.pointee = t }
public func vDSP_vadd(_ a: UnsafePointer<Float>, _ s: Int, _ b: UnsafePointer<Float>, _ bs: Int, _ o: UnsafeMutablePointer<Float>, _ os: Int, _ n: UInt) { for i in 0..<Int(n) { o[i*os] = a[i*s]+b[i*bs] } }
public func vDSP_maxmgvD(_ a: UnsafePointer<Double>, _ s: Int, _ o: UnsafeMutablePointer<Double>, _ n: UInt) { var t = 0.0; for i in 0..<Int(n) { t = max(t, abs(a[i*s])) }; o.pointee = t }
public func vDSP_convD(_ a: UnsafePointer<Double>, _ s: Int, _ f: UnsafePointer<Double>, _ fs: Int, _ o: UnsafeMutablePointer<Double>, _ os: Int, _ n: UInt, _ p: UInt) { for i in 0..<Int(n) { var t = 0.0; for j in 0..<Int(p) { t += a[(i+j)*s]*f[j*fs] }; o[i*os] = t } }
public typealias __CLPK_integer = Int32
public enum CBO { case a }
public let CblasRowMajor = CBO.a, CblasTrans = CBO.a, CblasNoTrans = CBO.a
public func cblas_dgemm(_ a: CBO,_ b: CBO,_ c: CBO,_ m: Int32,_ n: Int32,_ k: Int32,_ al: Double,_ A: UnsafePointer<Double>?,_ lda: Int32,_ B: UnsafePointer<Double>?,_ ldb: Int32,_ be: Double,_ C: UnsafeMutablePointer<Double>?,_ ldc: Int32) { fatalError("no BLAS in the lab") }
public func dsyev_(_ a: UnsafeMutablePointer<Int8>,_ b: UnsafeMutablePointer<Int8>,_ n: UnsafeMutablePointer<Int32>,_ m: UnsafeMutablePointer<Double>,_ l: UnsafeMutablePointer<Int32>,_ w: UnsafeMutablePointer<Double>,_ q: UnsafeMutablePointer<Double>,_ lw: UnsafeMutablePointer<Int32>,_ i: UnsafeMutablePointer<Int32>) { fatalError() }
public func vDSP_conv(_ a: UnsafePointer<Float>, _ s: Int, _ f: UnsafePointer<Float>, _ fs: Int, _ o: UnsafeMutablePointer<Float>, _ os: Int, _ n: UInt, _ p: UInt) { for i in 0..<Int(n) { var t: Float = 0; for j in 0..<Int(p) { t += a[(i+j)*s]*f[j*fs] }; o[i*os] = t } }
public func vDSP_desamp(_ a: UnsafePointer<Float>, _ df: Int, _ f: UnsafePointer<Float>, _ o: UnsafeMutablePointer<Float>, _ n: UInt, _ p: UInt) { for i in 0..<Int(n) { var t: Float = 0; for j in 0..<Int(p) { t += a[i*df+j]*f[j] }; o[i] = t } }
public func vDSP_vclr(_ o: UnsafeMutablePointer<Float>, _ s: Int, _ n: UInt) { for i in 0..<Int(n) { o[i*s] = 0 } }
public func vDSP_vmaxmg(_ a: UnsafePointer<Float>, _ s: Int, _ b: UnsafePointer<Float>, _ bs: Int, _ o: UnsafeMutablePointer<Float>, _ os: Int, _ n: UInt) { for i in 0..<Int(n) { o[i*os] = max(abs(a[i*s]), abs(b[i*bs])) } }
