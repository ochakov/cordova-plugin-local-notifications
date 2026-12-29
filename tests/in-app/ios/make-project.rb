# Creates a project with one UI test target that taps notification buttons of an app that is already installed.
# Usage: ruby make-project.rb <output directory>. xcodeproj comes with CocoaPods, which cordova-ios needs anyway.
require 'xcodeproj'

out = File.expand_path(ARGV.fetch(0))
project = Xcodeproj::Project.new(File.join(out, 'ButtonTapTests.xcodeproj'))
target = project.new_target(:ui_test_bundle, 'ButtonTapTests', :ios, '17.0', nil, :swift)
target.add_file_references([project.main_group.new_file(File.join(__dir__, 'ButtonTapTests.swift'))])
target.build_configurations.each do |config|
  config.build_settings.merge!(
    'PRODUCT_BUNDLE_IDENTIFIER' => 'local.notification.ButtonTapTests',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'INFOPLIST_KEY_NSAppTransportSecurity_NSAllowsArbitraryLoads' => 'YES',
    'SWIFT_VERSION' => '5.0',
    'CODE_SIGN_IDENTITY' => '-',
    'TARGETED_DEVICE_FAMILY' => '1'
  )
end
project.save

scheme = Xcodeproj::XCScheme.new
scheme.add_test_target(target)
scheme.save_as(project.path, 'ButtonTapTests')
puts project.path
