Pod::Spec.new do |s|
  s.name = 'Pushctl'
  s.version = '0.1.0'
  s.summary = 'Push notifications and delivery analytics for iOS'
  s.license = 'MIT'
  s.homepage = 'https://github.com/Flowgistics/Pushctl-iOS-SDK'
  s.author = 'Pushctl'
  s.source = { :git => 'https://github.com/Flowgistics/Pushctl-iOS-SDK.git', :tag => "v#{s.version}" }
  s.source_files = 'Sources/Pushctl/**/*.swift'
  s.ios.deployment_target = '15.0'
  s.swift_version = '6.0'
end
