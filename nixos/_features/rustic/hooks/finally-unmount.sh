#!/usr/bin/env bash
# Unmounts a specific directory.

echo "Unmounting..."
if fusermount -u "$1" 2>/dev/null || umount "$1"; then
	echo "Successfully unmounted $1"
else
	echo "Failed to unmount $1"
fi
