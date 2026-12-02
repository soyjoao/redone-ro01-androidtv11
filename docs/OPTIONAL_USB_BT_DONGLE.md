# Optional Mod: External USB Bluetooth Dongle (Realtek RTL8723BU `0bda:b720`)

The stock **REDONE RO01** hardware **does not include onboard Bluetooth**. The factory Android 10 image does not declare `android.hardware.bluetooth` (`PackageManager.FEATURE_BLUETOOTH == false`), so Bluetooth settings remain hidden by default.

Accordingly, the clean `v1.0-vanilla` release image restores stock Bluetooth-off behavior on both `/system` and `/vendor`.

If you attach an external **Realtek RTL8723BU (`0bda:b720`)** USB Wi-Fi/BT dongle and build a custom image with Bluetooth enabled, the following components in this repository support it:

---

## 1. Kernel Driver & Vendor HAL Changes (`vendor`)

Stock `/vendor` ships `rtl_btlpm.ko` (`4.9.170` aarch64 `modversions`), while `rtk_btusb.ko` for `0bda:b720` is **not** preinstalled on factory stock units:

1. **USB driver module (`rtk_btusb.ko`):** Must be built against the stock kernel `4.9.170` config + `Module.symvers` (`vermagic=4.9.170 SMP preempt mod_unload modversions aarch64`) and installed under `/vendor/modules/rtk_btusb.ko`.
2. **Device node permissions (`device-extras/bluetooth/ueventd.rc.diff`):**
   ```text
   /dev/rtkbt_dev                0660    bluetooth   net_bt_admin
   ```
3. **Feature XML (`device-extras/bluetooth/android.hardware.bluetooth_le.xml`):**
   Add `<feature name="android.hardware.bluetooth" />` alongside `android.hardware.bluetooth_le`.
4. **Vendor HAL (`android.hardware.bluetooth@1.0-impl.so`):**
   Stock vendor HAL defaults away from Realtek USB unless patched to select `libbt-realtek.so` (paired with [`bt_vendor.conf`](../device-extras/bluetooth/bt_vendor.conf) and [`rtkbt.conf`](../device-extras/bluetooth/rtkbt.conf) using `BtDeviceNode=?/dev/ttyS1:H5`).

---

## 2. System-Side Enablement (`system`)

1. **`patches/02_system_bt.patch`:** Isolates `BTM_BYPASS_EXTRA_ACL_SETUP` to `BR_EDR` in `stack/btm/btm_acl.cc` so BLE reconnects preserve `btm_ble_set_encryption`.
2. **Permissions in `device/phh/treble/base.mk`:** Include `android.hardware.bluetooth.xml` and `android.hardware.bluetooth_le.xml` in `/system/etc/permissions/` so `MainFragment.supportBluetooth()` enables **Remotes & Accessories** pairing in `TvSettings`.
3. **Init scripts (`device-extras/init/rtk_btusb.rc`):**
   Copy `rtk_btusb.rc` into `/system/etc/init/` and set:
   ```text
   setprop persist.vendor.overlay.bluetooth_vendor realtek
   setprop persist.vendor.overlay.bluetooth_support 1
   ```
4. **`TvSettings` UI Enhancements (already in `04_packages_apps_TvSettings.patch`):**
   Includes Connect/Disconnect multi-profile controls (`A2DP` + `HID_HOST`), a 2-minute discoverable toggle (`SCAN_MODE_CONNECTABLE_DISCOVERABLE`), and pairing filter removal once `FEATURE_BLUETOOTH` is enabled.
