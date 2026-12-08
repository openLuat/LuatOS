-- AIR8608 V2.0 schematic. The installed AirLCD_1100 shares the EVB's RGB
-- timings and GT911 wiring. Its LCD rail and panel reset have no host GPIO.
return function(config)
    config.board_name = "Air8608U V2.0"
    config.lcd.power_pin, config.lcd.reset_pin = nil, nil
    config.touch.reset_hold_ms = 20
    config.face_camera = {width=960, height=480, fps=15, power_pin=29, face_uart=2}
    config.audio = {source="air1103", uart_id=1, power_pin=6, volume=26}
    return config
end
