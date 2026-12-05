.PHONY: build test bundle clean

# swift-testing 的宏插件路径随工具链位置不同，从当前开发目录（CLT 或 Xcode）推导，
# 不写死具体路径：换 toolchain 位置后不会退化成不带插件的 swift test（那种失败是误导性的编译错误）
DEVELOPER_DIR := $(shell xcode-select -p 2>/dev/null)
TESTING_PLUGIN := $(wildcard $(DEVELOPER_DIR)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib)

build:
	swift build

test:
	swift test $(if $(TESTING_PLUGIN),-Xswiftc -load-plugin-library -Xswiftc $(TESTING_PLUGIN),)

bundle:
	./build-app.sh

clean:
	rm -rf build .build L-Sweep.app L-Sweep-source.tar.gz
