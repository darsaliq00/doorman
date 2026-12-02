# Doorman release: shrink + obfuscate. R8 renames and strips everything not
# kept here. Keep only what reflection or JNI reaches by name.

# gomobile bridge (Tailscale node): called by name from Kotlin and over JNI.
-keep class tsbridge.** { *; }
-keep class go.** { *; }
-keepclasseswithmembernames class * { native <methods>; }

# JSch (SSH for router setup) loads its ciphers and key exchanges by name.
-keep class com.jcraft.jsch.** { *; }
-dontwarn com.jcraft.jsch.**
-dontwarn org.bouncycastle.**
-dontwarn org.newsclub.**
-dontwarn com.sun.jna.**
-dontwarn org.ietf.jgss.**
-dontwarn org.slf4j.**
-dontwarn org.apache.logging.**

# ZXing (QR scan/encode) reaches some classes by name.
-keep class com.journeyapps.barcodescanner.** { *; }
-keep class com.google.zxing.** { *; }

# Keep the app's crash lines useful without revealing names: hide the mapping
# but keep line numbers.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# Strip all logging from the release build.
-assumenosideeffects class android.util.Log {
    public static *** d(...);
    public static *** v(...);
    public static *** i(...);
    public static *** w(...);
    public static *** e(...);
}

# AndroidX, Material and coroutines ship their own consumer rules.
