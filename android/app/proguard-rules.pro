# R8 configuration for the Resonanse release build.
#
# The Flutter Gradle plugin and the AAR consumer rules of media3/ExoPlayer,
# audio_service and the shared_preferences plugins already keep the classes
# those libraries reach reflectively. What follows are the rules that only this
# application can know about.

# MainActivity is instantiated by name from AndroidManifest.xml (and is the
# host for every MethodChannel), and audio_service resolves its Service and
# Receiver the same way. Manifest-referenced classes are normally kept
# automatically; the explicit rules make a future manifest edit non-fatal.
-keep class com.resonanse.resonanse.MainActivity { *; }
-keep class com.ryanheise.audioservice.** { *; }

# Flutter's JNI boundary and plugin registration.
-keep class io.flutter.embedding.engine.FlutterJNI { *; }
-keep class io.flutter.plugin.common.** { *; }
-keep class io.flutter.plugins.** { *; }

# MethodChannel arguments cross the JNI boundary as plain maps/lists, so the
# codec classes must keep their members.
-keep class io.flutter.plugin.common.StandardMessageCodec { *; }
-keep class io.flutter.plugin.common.StandardMethodCodec { *; }

# Kotlin metadata is consumed by reflection in a few AndroidX libraries.
-keep class kotlin.Metadata { *; }

# ExoPlayer/media3 selects extractors and renderers by class name.
-dontwarn com.google.android.exoplayer2.**
-dontwarn androidx.media3.**

# Keep the line numbers needed to symbolise a stack trace, and map the source
# file name so a retraced trace still points at a real file.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# Annotations are load-bearing for AndroidX and for Kotlin's null checks.
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
