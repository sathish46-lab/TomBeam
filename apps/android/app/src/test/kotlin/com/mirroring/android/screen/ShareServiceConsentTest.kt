package com.mirroring.android.screen

import android.app.Activity
import com.mirroring.android.screen.ShareService
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ShareServiceConsentTest {

    @Test
    fun approvedConsentAllowsSharing() {
        assertTrue(ShareService.consentValid(Activity.RESULT_OK, true))
    }

    @Test
    fun deniedConsentNeverStartsSharing() {
        assertFalse(ShareService.consentValid(Activity.RESULT_CANCELED, false))
    }

    @Test
    fun cancelledConsentNeverStartsSharing() {
        assertFalse(ShareService.consentValid(Activity.RESULT_CANCELED, true))
    }

    @Test
    fun missingResultDataNeverStartsSharing() {
        assertFalse(ShareService.consentValid(Activity.RESULT_OK, false))
    }
}
