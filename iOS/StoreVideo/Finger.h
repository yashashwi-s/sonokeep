#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

/// One finger that follows a path at an exact speed. XCTest's own drag only knows straight lines at one speed,
/// and that is what makes a robot look like a robot.
@interface Finger : NSObject
/// points: CGPoint values, times: seconds from the start, one for each point. Returns what went wrong, or nil.
+ (nullable NSString *)follow:(nonnull NSArray<NSValue *> *)points times:(nonnull NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation;
/// The short side of the screen in points. The robot sets it, because the test program itself runs in a smaller window.
@property (class, nonatomic) double width;
@end
