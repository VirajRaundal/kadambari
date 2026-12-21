package com.kadambari.reader

import com.kadambari.reader.pdf.PdfRenderChannelHandler
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.kadambari.reader/pdf_render",
        ).setMethodCallHandler(PdfRenderChannelHandler())
    }
}
