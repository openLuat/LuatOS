-- Copy this file to tc_iot_config.lua and fill in this device's credentials.
-- Download tc_iot_config.lua with the UI Demo; keep its contents private.
-- The business token is obtained automatically after device authentication.
return {
    product_id = "",
    device_name = "",
    device_secret = "",
    region = "china",
    model_id = "",
    wxa_appid = "",
    voip_type = 2, -- 0: release, 1: development, 2: trial
    data_path = "/tc_iot/voip",
    wifi_ssid = "",
    wifi_password = "",

    -- Empty uses https://wxvoip.luatos.com/api/twecall/device-status.
    -- A custom HTTPS backend must implement the device authentication APIs.
    call_status_url = "",

    -- Optional: select a specific authorized user when several are available.
    -- call_open_id = "",
}
