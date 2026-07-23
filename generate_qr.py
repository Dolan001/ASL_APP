#!/usr/bin/env python3
"""
ASL QR Sticker Generator
Usage: python generate_qr.py --mac "68:25:DD:12:34:56"
"""

import qrcode
import argparse
import os

# YOUR BATCH SECRET - CHANGE THIS WHEN YOU ROTATE
APP_SECRET = "ASL-SEC-2024-Xk9#mP2$vL7@nQ4&wR8*"

def generate_sticker(mac, secret, output_dir="./stickers/"):
    data = f"ASL://{mac}/{secret}"
    
    qr = qrcode.QRCode(
        version=5,
        error_correction=qrcode.constants.ERROR_CORRECT_H,
        box_size=12,
        border=4,
    )
    qr.add_data(data)
    qr.make(fit=True)
    
    img = qr.make_image(fill_color="black", back_color="white")
    
    os.makedirs(output_dir, exist_ok=True)
    filename = os.path.join(output_dir, f"asl_sticker_{mac.replace(':', '')}.png")
    img.save(filename)
    
    print(f"Generated: {filename}")
    print(f"MAC: {mac}")
    print(f"Secret: {secret}")
    print(f"QR Data: {data}")
    return filename

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Generate ASL QR stickers")
    parser.add_argument("--mac", default="68:25:dd:31:fa:48", help="Device MAC (e.g., 68:25:DD:12:34:56)")
    parser.add_argument("--secret", default=APP_SECRET, help="Override batch secret")
    parser.add_argument("--dir", default="./stickers/", help="Output directory")
    args = parser.parse_args()
    
    generate_sticker(args.mac, args.secret, args.dir)