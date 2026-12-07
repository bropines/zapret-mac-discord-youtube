# ZapretMac engine (zapret2 core, macOS/utun).
#
# Produces a universal `utunws` binary. PUC Lua 5.4 is vendored in lua/ and linked
# statically: the app must run on a stock macOS with no Homebrew and no LuaJIT.
#
#   make mac     universal arm64 + x86_64 (needs SDKROOT)
#   make native  current architecture only, for quick local checks

CC ?= cc
OPTIMIZE ?= -Os
WARN = -Wno-address-of-packed-member -Wno-deprecated-declarations
CFLAGS += -std=gnu99 $(OPTIMIZE) -flto=auto -ffunction-sections -fdata-sections $(WARN) -Ilua
LDFLAGS += -flto=auto -Wl,-dead_strip
LIBS = -lz

# Lua 5.4 is C89/C99 but not gnu99-clean under -std=gnu99 only in its own warnings.
LUA_CFLAGS = -std=gnu99 $(OPTIMIZE) -flto=auto -ffunction-sections -fdata-sections \
             -DLUA_USE_MACOSX -DLUA_COMPAT_5_3 -Wno-deprecated-declarations -Ilua

ENGINE_SRC = $(wildcard *.c) $(wildcard crypto/*.c)
LUA_SRC    = $(wildcard lua/*.c)

MIN_ARM = arm64-apple-macos14.0
MIN_X86 = x86_64-apple-macos14.0

.PHONY: mac native clean

mac:
	$(MAKE) arch TARGET=$(MIN_ARM) OUT=utunwsa
	$(MAKE) arch TARGET=$(MIN_X86) OUT=utunwsx
	strip utunwsa utunwsx
	lipo -create -output utunws utunwsa utunwsx
	rm -f utunwsa utunwsx

native:
	$(CC) $(LUA_CFLAGS) -c $(LUA_SRC) && mkdir -p .o && mv *.o .o/ 2>/dev/null || true
	$(CC) $(CFLAGS) -o utunws $(ENGINE_SRC) .o/*.o $(LIBS) $(LDFLAGS)
	rm -rf .o

# one architecture: Lua and the engine are compiled with different flag sets, so the
# objects are built into a per-arch directory and linked together.
arch:
	rm -rf .o-$(OUT) && mkdir -p .o-$(OUT)
	for f in $(LUA_SRC); do \
	  $(CC) $(LUA_CFLAGS) -isysroot "$(SDKROOT)" -target $(TARGET) -c $$f -o .o-$(OUT)/lua_`basename $$f .c`.o || exit 1; \
	done
	for f in $(ENGINE_SRC); do \
	  $(CC) $(CFLAGS) -isysroot "$(SDKROOT)" -target $(TARGET) -c $$f -o .o-$(OUT)/eng_`echo $$f | tr / _ | sed 's/\.c$$//'`.o || exit 1; \
	done
	$(CC) $(CFLAGS) -isysroot "$(SDKROOT)" -target $(TARGET) -o $(OUT) .o-$(OUT)/*.o $(LIBS) $(LDFLAGS)
	rm -rf .o-$(OUT)

clean:
	rm -f utunws utunwsa utunwsx
	rm -rf .o .o-utunwsa .o-utunwsx
