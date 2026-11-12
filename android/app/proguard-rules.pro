# Flutter/plugins já trazem suas regras; mantém ML Kit usado pelo mobile_scanner.
-keep class com.google.mlkit.** { *; }
-dontwarn com.google.android.play.core.**

# google_mlkit_text_recognition referencia módulos opcionais de outros
# alfabetos que o app NÃO inclui (só o reconhecedor latino) — sem estes
# -dontwarn o R8 falha em release (missing_rules.txt).
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
