# Preserve Room / WorkManager database reflection classes used by plugins & AndroidX startup
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.work.** { *; }
-keep class androidx.work.impl.** { *; }
-keep class androidx.room.** { *; }
-keep class androidx.startup.** { *; }
-dontwarn androidx.work.**
-dontwarn androidx.room.**

# flutter_local_notifications
-keep class com.dexterous.** { *; }
-dontwarn com.dexterous.**

# Quran Lab TajweedFormer SDK / JNI
-keep class ai.quranlab.** { *; }
-keepclassmembers class ai.quranlab.** { *; }
-dontwarn ai.quranlab.**

# Flutter wrapper & annotations
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Optional Play Core deferred-components classes referenced by Flutter embedding
-dontwarn com.google.android.play.core.**

# Keep Gson / serialization reflection safe if pulled transitively
-keepclassmembers class * {
    @androidx.annotation.Keep <methods>;
    @androidx.annotation.Keep <fields>;
}
-keep @androidx.annotation.Keep class * { *; }

# Audio recording, playback & SQLite plugins
-keep class com.llfbandit.record.** { *; }
-keep class xyz.luan.audioplayers.** { *; }
-keep class com.tekartik.sqflite.** { *; }
-dontwarn com.llfbandit.record.**
-dontwarn xyz.luan.audioplayers.**
-dontwarn com.tekartik.sqflite.**
