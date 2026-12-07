{ pkgs, stateDir, wsiLayerSrc ? null }:

let
  inherit (pkgs) lib;

  maliLib = "${stateDir}/mali/lib";

  incFlags = lib.concatMapStringsSep " " (d: "-isystem ${d}") [
    "${lib.getDev pkgs.libglvnd}/include"
    "${lib.getDev pkgs.libdrm}/include/libdrm"
    "${pkgs.linuxHeaders}/include"
  ];
  glvnd = "${lib.getLib pkgs.libglvnd}/lib";

  runpath = "-Wl,--enable-new-dtags";
in
rec {
  eglShim = pkgs.runCommandCC "egl-mali-shim" { } ''
    mkdir -p $out/lib
    $CC -O2 -shared -fPIC ${incFlags} -o $out/lib/egl-mali-shim.so ${./src/egl-mali-shim.c} -ldl
  '';

  probes = pkgs.runCommandCC "tarkin-mali-probes" { } ''
    mkdir -p $out/bin
    libs="-L${glvnd} -l:libEGL.so.1 -l:libGLESv2.so.2 -ldl"
    $CC -O2 ${incFlags} ${runpath} -o $out/bin/shim-probe ${./src/shim-probe.c} $libs
    $CC -O2 ${incFlags} ${runpath} -o $out/bin/mali-probe ${./src/mali-probe.c} $libs
  '';

  maliStub = pkgs.runCommandCC "libmali-stub" { } ''
    mkdir -p $out/lib
    echo 'void tarkin_libmali_stub(void) {}' > stub.c
    $CC -shared -fPIC -Wl,-soname,libmali.so.0 -o $out/lib/libmali.so.0 stub.c
  '';

  niriEgl = pkgs.runCommandCC "tarkin-niri-egl" { } ''
    mkdir -p $out/lib $out/bin
    cp ${./src/egl-mali-shim.c} shim.c
    chmod u+w shim.c
    pat='{"eglQueryString", (void \*)eglQueryString},'
    [ "$(grep -c "$pat" shim.c)" = 1 ] || { echo "unexpected shim source: eglQueryString table entry not found exactly once" >&2; exit 1; }
    sed -i 's|^\(    {"eglQueryString", (void \*)eglQueryString},\)$|\1\n    {"eglGetProcAddress", (void *)eglGetProcAddress},|' shim.c
    [ "$(grep -c '"eglGetProcAddress", (void \*)eglGetProcAddress' shim.c)" = 1 ] || { echo "niri patch of the shim did not apply" >&2; exit 1; }
    $CC -O2 -shared -fPIC ${incFlags} -Wl,-soname,libEGL.so.1 -Wl,-Bsymbolic -Wl,--no-as-needed \
      ${runpath} -Wl,-rpath,${maliLib} -o $out/lib/libEGL.so.1 shim.c -L${maliStub}/lib -l:libmali.so.0 -ldl
    $CC -O2 -o $out/bin/niri-egl-probe ${./src/niri-egl-probe.c} -ldl
  '';

  wsiLayer = pkgs.stdenv.mkDerivation {
    pname = "vulkan-wsi-layer-tarkin";
    version = "f5148d4";
    src = wsiLayerSrc;
    patches = [ ./src/vulkan-wsi-layer-quigon.patch ];
    nativeBuildInputs = [ pkgs.cmake pkgs.pkg-config pkgs.wayland-scanner ];
    buildInputs = [ pkgs.vulkan-headers pkgs.wayland pkgs.wayland-protocols pkgs.libdrm ];
    postPatch = ''
      substituteInPlace wsi/wayland/surface_properties.cpp \
        --replace-fail "override_params = { 2, 0 };" "override_params = { 4, 0 };"
      sed -i 's/ -Werror//g' CMakeLists.txt
    '';
    cmakeFlags = [
      "-DCMAKE_BUILD_TYPE=Release"
      "-DBUILD_WSI_HEADLESS=1"
      "-DBUILD_WSI_WAYLAND=1"
      "-DSELECT_EXTERNAL_ALLOCATOR=dma_buf_heaps"
      "-DWSIALLOC_MEMORY_HEAP_NAME=system"
      "-DKERNEL_HEADER_DIR=${pkgs.linuxHeaders}/include"
    ];
    installPhase = ''
      runHook preInstall
      install -Dm755 libVkLayer_window_system_integration.so $out/layer/libVkLayer_window_system_integration.so
      install -Dm644 VkLayer_window_system_integration.json $out/layer/VkLayer_window_system_integration.json
      runHook postInstall
    '';
  };

  icdJson = pkgs.writeText "mali_icd.json" ''
    { "file_format_version": "1.0.0", "ICD": { "library_path": "${maliLib}/libmali.so.0", "api_version": "1.3.211" } }
  '';
}
