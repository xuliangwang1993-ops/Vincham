/// Conversions for flutter_rust_bridge 64-bit integers.
///
/// FRB maps i64 to [int] on native platforms and to [BigInt] on the web
/// (JavaScript numbers cannot hold every 64-bit value exactly). These helpers
/// let shared UI code compile and behave the same on both.
library;

int platformInt64ToInt(Object value) {
  if (value is int) return value;
  if (value is BigInt) return value.toInt();
  throw ArgumentError.value(value, 'value', 'expected int or BigInt');
}
