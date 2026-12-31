package com.mirroring.android

import com.mirroring.android.network.JsonException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class UpdateReleaseParserTest {
    private val digestHex = "a".repeat(64)

    private fun releaseJson(
        digest: String? = "sha256:$digestHex",
        downloadUrl: String = "https://github.com/sathish46-lab/TomBeam/releases/download/v0.3.1/Mirroring.apk",
        tag: String = "v0.3.1",
        releaseUrl: String = "https://github.com/sathish46-lab/TomBeam/releases/tag/v0.3.1",
    ): String {
        val digestField = digest?.let { "\"digest\":\"$it\"," } ?: ""
        return """
            {
              "tag_name":"$tag",
              "html_url":"$releaseUrl",
              "assets":[
                {"name":"notes.txt","browser_download_url":"https://github.com/sathish46-lab/TomBeam/releases/download/v0.3.1/notes.txt"},
                {
                  "name":"Mirroring.apk",
                  "size":4733552,
                  "browser_download_url":"$downloadUrl",
                  $digestField
                  "content_type":"application/vnd.android.package-archive"
                }
              ]
            }
        """.trimIndent()
    }

    @Test
    fun parsesLatestReleaseAndApkAsset() {
        val release = UpdateReleaseParser.parse(releaseJson(digest = "SHA256:${digestHex.uppercase()}"))

        assertEquals("0.3.1", release.version)
        assertEquals("https://github.com/sathish46-lab/TomBeam/releases/tag/v0.3.1", release.releaseUrl)
        val apk = assertNotNull(release.apk)
        assertEquals("Mirroring.apk", apk.name)
        assertEquals("https://github.com/sathish46-lab/TomBeam/releases/download/v0.3.1/Mirroring.apk", apk.downloadUrl)
        assertEquals(digestHex, apk.sha256)
        assertEquals(4733552L, apk.size)
    }

    @Test
    fun missingDigestLeavesNoInstallableApk() {
        val release = UpdateReleaseParser.parse(releaseJson(digest = null))
        assertEquals("0.3.1", release.version)
        assertNull(release.apk)
    }

    @Test
    fun invalidDigestLeavesNoInstallableApk() {
        assertNull(UpdateReleaseParser.parse(releaseJson(digest = "sha256:not-a-digest")).apk)
        assertNull(UpdateReleaseParser.parse(releaseJson(digest = "md5:$digestHex")).apk)
        assertNull(UpdateReleaseParser.parse(releaseJson(digest = "sha256:${"g".repeat(64)}")).apk)
    }

    @Test
    fun rejectsNonHttpsOrNonGitHubUrls() {
        assertNull(UpdateReleaseParser.parse(releaseJson(downloadUrl = "http://github.com/x.apk")).apk)
        assertNull(UpdateReleaseParser.parse(releaseJson(downloadUrl = "https://example.com/x.apk")).apk)
        assertFailsWith<JsonException> {
            UpdateReleaseParser.parse(releaseJson(releaseUrl = "http://example.com/release"))
        }
    }

    @Test
    fun rejectsMissingOrBlankTag() {
        assertFailsWith<JsonException> { UpdateReleaseParser.parse(releaseJson(tag = "")) }
        assertFailsWith<JsonException> { UpdateReleaseParser.parse(releaseJson(tag = "v")) }
    }

    @Test
    fun parsesSha256DigestAndBytes() {
        assertEquals(digestHex, UpdateReleaseParser.parseSha256Digest("sha256:${digestHex.uppercase()}"))
        assertNull(UpdateReleaseParser.parseSha256Digest(null))
        assertNull(UpdateReleaseParser.parseSha256Digest("sha256:"))
        val bytes = UpdateReleaseParser.parseSha256("00".repeat(31) + "ff")
        assertNotNull(bytes)
        assertEquals(32, bytes.size)
        assertTrue(bytes.take(31).all { it == 0.toByte() })
        assertEquals(0xff.toByte(), bytes.last())
        assertNull(UpdateReleaseParser.parseSha256("abc"))
        assertNull(UpdateReleaseParser.parseSha256("zz".repeat(32)))
    }
}
