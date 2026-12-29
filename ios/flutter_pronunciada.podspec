Pod::Spec.new do |s|
  s.name             = 'flutter_pronunciada'
  s.version          = '2.0.0'
  s.summary          = 'On-device CPU English pronunciation assessment plugin powered by moglearn/pronunciada.'
  s.description      = 'Flutter FFI plugin wrapping moglearn/pronunciada (release v2.0.0) and ONNX Runtime (1.28.2) for offline pronunciation scoring.'
  s.homepage         = 'https://github.com/thusbest-org/flutter_pronunciada'
  s.license          = { :type => 'LicenseRef-MITNC-1.0', :file => '../LICENSE' }
  s.author           = { 'thusbest-org' => 'dev@thusbest.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'flutter_pronunciada/Sources/flutter_pronunciada/**/*'
  s.vendored_frameworks = 'flutter_pronunciada/Frameworks/PronunciadaCApi.xcframework', 'flutter_pronunciada/Frameworks/onnxruntime.xcframework'
  s.frameworks       = 'Accelerate'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }
end
