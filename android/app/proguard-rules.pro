# Preserve Kadambari platform channels and native JNI bridges under R8 minification.
-keep class com.kadambari.reader.** { *; }
-dontwarn java.lang.invoke.StringConcatFactory
