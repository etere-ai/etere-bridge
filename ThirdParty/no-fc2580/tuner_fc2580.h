/* SPDX-License-Identifier: GPL-2.0-or-later
 * Copyright (C) 2026 Andrea Piani
 *
 * Stands in for librtlsdr's FC2580 tuner driver. The original came out of a
 * vendor kernel tarball and carries no licence notice, so it is not shipped.
 * The app turns down sticks with this tuner before any of this is reached.
 */
#ifndef TUNER_FC2580_H
#define TUNER_FC2580_H

/* Where the chip answers on the I2C bus: librtlsdr still has to recognise it. */
#define FC2580_I2C_ADDR 0xac
#define FC2580_CHECK_ADDR 0x01
#define FC2580_CHECK_VAL 0x56

int fc2580_Initialize(void *tuner);
int fc2580_SetRfFreqHz(void *tuner, unsigned long hz);
int fc2580_SetBandwidthMode(void *tuner, int mode);

#endif
