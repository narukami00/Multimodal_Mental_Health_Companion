# ONNX Runtime Android bridge

The Java classes and four native JNI bridges under android/app are derived from Microsoft com.microsoft.onnxruntime:onnxruntime-android:1.28.0. The [preparation script](../../tool/prepare_onnxruntime.py) rewrites the JNI version requirement and ELF hash from VERS_1.28.0 to VERS_1.28.2 to share the native runtime supplied by sherpa_onnx. Do not add another native runtime.

The [license](LICENSE) and [third-party notices](ThirdPartyNotices.txt) are from the [upstream v1.28.0 release](https://github.com/microsoft/onnxruntime/tree/v1.28.0).
