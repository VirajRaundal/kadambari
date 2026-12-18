package com.kadambari.reader.ocr

import android.content.Context
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class OcrChannelHandler(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler {

    companion object {
        private val latinRecognizer: TextRecognizer by lazy {
            TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        }
        private val devanagariRecognizer: TextRecognizer by lazy {
            TextRecognition.getClient(DevanagariTextRecognizerOptions.Builder().build())
        }
        private val ocrExecutor = Executors.newSingleThreadExecutor()
    }

    private data class OcrExtraction(
        val spans: List<Map<String, Any>>,
        val avgConfidence: Double,
        val devanagariChars: Int,
        val nonWsChars: Int,
    )

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "recognizePage") {
            result.notImplemented()
            return
        }

        val imagePath = call.argument<String>("imagePath")
        if (imagePath.isNullOrBlank()) {
            result.error("INVALID_ARGS", "imagePath is required", null)
            return
        }
        val scriptHint = (call.argument<String>("script") ?: "auto").lowercase()

        ocrExecutor.execute {
            try {
                val payload = runMlKitOcr(imagePath, scriptHint)
                mainHandler.post { result.success(payload) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "MLKIT_OCR_ERROR",
                        e.message ?: "Offline text recognition failed",
                        null,
                    )
                }
            }
        }
    }

    private fun runMlKitOcr(imagePath: String, scriptHint: String): Map<String, Any> {
        val file = File(imagePath)
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(imagePath, boundsOpts)
        val imgWidth = boundsOpts.outWidth.coerceAtLeast(1).toDouble()
        val imgHeight = boundsOpts.outHeight.coerceAtLeast(1).toDouble()
        val image = InputImage.fromFilePath(appContext, Uri.fromFile(file))

        val (chosen, detectedScript) = when (scriptHint) {
            "devanagari" -> {
                val res = extractSpans(Tasks.await(devanagariRecognizer.process(image)), imgWidth, imgHeight)
                res to "devanagari"
            }
            "latin" -> {
                val res = extractSpans(Tasks.await(latinRecognizer.process(image)), imgWidth, imgHeight)
                res to "latin"
            }
            else -> {
                val latin = extractSpans(Tasks.await(latinRecognizer.process(image)), imgWidth, imgHeight)
                val needsIndicProbe = latin.avgConfidence < 0.65 || latin.nonWsChars < 12
                if (!needsIndicProbe) {
                    latin to "latin"
                } else {
                    val deva = extractSpans(Tasks.await(devanagariRecognizer.process(image)), imgWidth, imgHeight)
                    if (deva.devanagariChars >= 6 &&
                        deva.avgConfidence * (deva.nonWsChars.coerceAtMost(200)) >
                        latin.avgConfidence * (latin.nonWsChars.coerceAtMost(200))
                    ) {
                        deva to "devanagari"
                    } else {
                        latin to "latin"
                    }
                }
            }
        }

        return mapOf(
            "spans" to chosen.spans,
            "avgConfidence" to chosen.avgConfidence,
            "detectedScript" to detectedScript,
        )
    }

    private fun extractSpans(
        visionText: Text,
        imgWidth: Double,
        imgHeight: Double,
    ): OcrExtraction {
        val spans = ArrayList<Map<String, Any>>(128)
        var confidenceSum = 0.0
        var lineCount = 0
        var devanagariChars = 0
        var nonWsChars = 0

        for (block in visionText.textBlocks) {
            for (line in block.lines) {
                val lineConf = (line.confidence ?: 0.85f).toDouble().coerceIn(0.0, 1.0)
                confidenceSum += lineConf
                lineCount++

                for (element in line.elements) {
                    val text = element.text.trim()
                    if (text.isEmpty()) continue
                    for (ch in text) {
                        if (!ch.isWhitespace()) nonWsChars++
                        if (ch in '\u0900'..'\u097F') devanagariChars++
                    }
                    val box = element.boundingBox ?: line.boundingBox ?: continue
                    val elemConf = (element.confidence ?: 0.85f).toDouble().coerceIn(0.0, 1.0)

                    spans.add(
                        mapOf(
                            "text" to text,
                            "x0" to (box.left / imgWidth).coerceIn(0.0, 1.0),
                            "y0" to (box.top / imgHeight).coerceIn(0.0, 1.0),
                            "x1" to (box.right / imgWidth).coerceIn(0.0, 1.0),
                            "y1" to (box.bottom / imgHeight).coerceIn(0.0, 1.0),
                            "confidence" to elemConf,
                        ),
                    )
                }
            }
        }

        val avgConfidence = if (lineCount > 0) confidenceSum / lineCount else 0.0
        return OcrExtraction(spans, avgConfidence, devanagariChars, nonWsChars)
    }
}
