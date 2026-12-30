package com.mirroring.android

import java.net.URL
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class AppLinksTest {

    @Test
    fun privacyPolicyUrlIsValidHttpsWithHost() {
        val url = URL(AppLinks.PRIVACY_POLICY_URL)
        assertEquals("https", url.protocol)
        assertNotNull(url.host)
        assertTrue(url.host.isNotEmpty())
    }
}
