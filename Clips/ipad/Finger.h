#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

/// One finger that follows a path at an exact speed, and keys of a hardware keyboard.
/// XCTest's own drag only knows straight lines at one speed, and that is what makes a robot look like a robot.
@interface Finger : NSObject
/// points: CGPoint values, times: seconds from the start, one for each point. Returns what went wrong, or nil.
/// orientation: the UIInterfaceOrientation the points are meant in. 3 is an iPad turned to the left.
+ (nullable NSString *)follow:(nonnull NSArray<NSValue *> *)points times:(nonnull NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation;
/// Presses one key together with modifier keys, as an attached keyboard does. flags: XCUIKeyModifierFlags.
+ (nullable NSString *)press:(nonnull NSString *)key flags:(NSUInteger)flags in:(nonnull id)app;
@end
