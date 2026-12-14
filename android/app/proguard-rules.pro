# R8 rules for the GripHub AI Agent release build.
#
# The app itself is reached from Dart over MethodChannels and from the Android
# framework through the manifest, so the surface R8 must not touch is small but
# easy to break: manifest components, plugin registration, WebView JavaScript
# bridges and anything the framework instantiates by name. Keep the rules
# defensive rather than clever; the goal is a build that still starts.

# Keep the line/source information so release stack traces stay readable, and the
# annotation/signature metadata that reflection-based libraries (and Kotlin) use.
-keepattributes SourceFile,LineNumberTable
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-keepattributes RuntimeVisibleAnnotations,RuntimeVisibleParameterAnnotations
-keepattributes RuntimeVisibleTypeAnnotations,RuntimeInvisibleAnnotations
-keepattributes RuntimeInvisibleParameterAnnotations,RuntimeInvisibleTypeAnnotations

# Flutter embedding and the generated plugin registrant. The engine looks these
# up by name (GeneratedPluginRegistrant is reflectively loaded and every plugin
# class is instantiated from it), so they must survive both shrinking and renaming.
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.embedding.** { *; }
-dontwarn io.flutter.embedding.**

# Plugin registrant is generated per build; keep its entry point whatever the
# generated package name is.
-keep class **.GeneratedPluginRegistrant { *; }
-keep class * implements io.flutter.embedding.engine.plugins.FlutterPlugin { *; }

# Manifest components: activities, services, receivers, providers and app widgets
# are created by the framework from their fully-qualified names in the merged
# manifest. Keep the app's whole component namespace, including the widgets and
# tiles that are only referenced by meta-data.
-keep,allowshrinking class id.griphub.agent.** { *; }
-keep class id.griphub.agent.MainActivity { *; }
-keep class id.griphub.agent.ShareActivity { *; }
-keep class id.griphub.agent.ProcessTextActivity { *; }
-keep class id.griphub.agent.PanelActivity { *; }
-keep class id.griphub.agent.WidgetActionActivity { *; }
-keep class id.griphub.agent.BridgeActivity { *; }
-keep class id.griphub.agent.AgentService { *; }
-keep class id.griphub.agent.CompanionService { *; }
-keep class id.griphub.agent.BubbleService { *; }
-keep class id.griphub.agent.CompanionAccessibilityService { *; }
-keep class id.griphub.agent.NewChatTile { *; }
-keep class id.griphub.agent.QuickWidget { *; }
-keep class id.griphub.agent.AskWidget { *; }
-keep class id.griphub.agent.StatusWidget { *; }
-keep class id.griphub.agent.StopReceiver { *; }
-keep class id.griphub.agent.UpdateReceiver { *; }
-keep class id.griphub.agent.Notifications { *; }
-keep class id.griphub.agent.Shortcuts { *; }

# Subclasses of framework component types declared in the manifest, in case a
# component is added without its own keep rule above.
-keep public class * extends android.app.Activity
-keep public class * extends android.app.Service
-keep public class * extends android.content.BroadcastReceiver
-keep public class * extends android.content.ContentProvider
-keep public class * extends android.app.Application
-keep public class * extends android.app.backup.BackupAgent
-keep public class * extends android.appwidget.AppWidgetProvider

# WebView JavaScript bridges (webview_flutter_android and any plugin that injects
# an object): methods annotated with @JavascriptInterface are called from JS by
# name and are invisible to R8's call graph.
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}
-keep @android.webkit.JavascriptInterface class * { *; }

# JNI: native methods are resolved by symbol name at runtime and must not be
# renamed or removed, nor may the classes declaring them.
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}

# Parcelable CREATOR fields are read reflectively by the framework.
-keepclassmembers class * implements android.os.Parcelable {
    public static final android.os.Parcelable$Creator *;
    public static final ** CREATOR;
}

# Enums are serialized/looked up by name (values()/valueOf()) in a few plugins and
# in saved state; keep the members and their names.
-keepclassmembers enum * {
    public static **[] values();
    public static ** valueOf(java.lang.String);
    **[] $VALUES;
}

# androidx.biometric / local_auth: the prompt and its callback are wired by the
# framework and by class name in some paths.
-keep class androidx.biometric.** { *; }
-keep class androidx.core.hardware.fingerprint.** { *; }
-dontwarn androidx.biometric.**

# AndroidX appcompat themes and resources referenced from the manifest.
-keep class androidx.appcompat.** { *; }
-dontwarn androidx.appcompat.**

# Keep annotations themselves (some libraries read them at runtime).
-keep,allowobfuscation @interface androidx.annotation.Keep
-keep @androidx.annotation.Keep class * { *; }

# Keep Kotlin metadata so libraries that inspect it keep working; do not disable
# obfuscation globally.
-keep class kotlin.Metadata { *; }
-keepclassmembers class kotlin.Metadata { public <methods>; }

# Serialization-friendly: classes implementing java.io.Serializable keep their
# serialVersionUID field if present.
-keepclassmembers class * implements java.io.Serializable {
    static final long serialVersionUID;
    private static final java.io.ObjectStreamField[] serialPersistentFields;
    private void writeObject(java.io.ObjectOutputStream);
    private void readObject(java.io.ObjectInputStream);
    java.lang.Object writeReplace();
    java.lang.Object readResolve();
}
