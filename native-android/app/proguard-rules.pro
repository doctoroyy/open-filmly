# =============================================================================
# Open Filmly Android Release R8 / ProGuard Rules
# =============================================================================

# Preserve line numbers and annotations for readable crash stack traces and reflection
-keepattributes SourceFile,LineNumberTable
-keepattributes Signature,InnerClasses,EnclosingMethod
-keepattributes RuntimeVisibleAnnotations,RuntimeVisibleParameterAnnotations,AnnotationDefault

# -----------------------------------------------------------------------------
# 1. Kotlin Serialization (kotlinx.serialization)
# -----------------------------------------------------------------------------
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

# Keep `Companion` objects and `serializer()` factories on @Serializable classes
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# Keep generated $$serializer classes and Companion serializer() for all @Serializable models
-keep,includedescriptorclasses class com.openfilmly.core.models.**$$serializer { *; }
-keepclassmembers class com.openfilmly.core.models.** {
    *** Companion;
}
-keepclasseswithmembers class com.openfilmly.core.models.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep @kotlinx.serialization.Serializable class * { *; }
-keepclassmembers class * {
    @kotlinx.serialization.SerialName <fields>;
}

# Keep enum values() / valueOf() used by Kotlin Serialization
-keepclassmembers enum com.openfilmly.** {
    public static **[] values();
    public static ** valueOf(java.lang.String);
}

# -----------------------------------------------------------------------------
# 2. AndroidX Media3 / ExoPlayer
# -----------------------------------------------------------------------------
-keep class androidx.media3.exoplayer.** { *; }
-keep class androidx.media3.ui.** { *; }
-keep class androidx.media3.common.** { *; }
-keep class androidx.media3.datasource.** { *; }
-keep class androidx.media3.extractor.** { *; }
-dontwarn androidx.media3.**

# -----------------------------------------------------------------------------
# 3. VideoLAN LibVLC (JNI native callbacks & bindings)
# -----------------------------------------------------------------------------
# libvlc.so / libvlcjni.so invokes Java/Kotlin methods and fields by name via JNI.
-keep class org.videolan.libvlc.** { *; }
-keep interface org.videolan.libvlc.** { *; }
-keepclassmembers class org.videolan.libvlc.** {
    native <methods>;
    <fields>;
    <methods>;
}
-dontwarn org.videolan.libvlc.**

# -----------------------------------------------------------------------------
# 4. Google Play Billing Library v7
# -----------------------------------------------------------------------------
-keep class com.android.billingclient.api.** { *; }
-keep class com.android.vending.billing.** { *; }
-keep class com.google.android.gms.internal.play_billing.** { *; }
-dontwarn com.android.billingclient.**
-dontwarn com.google.android.gms.internal.play_billing.**

# -----------------------------------------------------------------------------
# 5. App Entry Points & Kotlin Coroutines
# -----------------------------------------------------------------------------
-keep class com.openfilmly.open_filmly.MainActivity { *; }
-keepnames class kotlinx.coroutines.internal.MainDispatcherFactory {}
-keepnames class kotlinx.coroutines.CoroutineExceptionHandler {}
-dontwarn kotlinx.coroutines.**
