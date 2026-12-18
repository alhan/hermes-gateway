# Flutter standard R8 rules.
# Keep the Flutter engine and all of the Dart runtime; the engine is a
# black box to R8 and reflection-based entry points must survive.
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.**
