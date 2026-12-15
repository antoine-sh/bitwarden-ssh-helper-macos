.PHONY: app install clean

APP := build/BitwardenSSHHelper.app

app:
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp "$$(swift build -c release --show-bin-path)/BitwardenSSHHelper" $(APP)/Contents/MacOS/BitwardenSSHHelper
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	codesign --force --options runtime --sign - $(APP)

install: app
	rm -rf /Applications/BitwardenSSHHelper.app
	cp -R $(APP) /Applications/

clean:
	rm -rf build
