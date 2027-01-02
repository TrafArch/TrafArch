package com.kajolno.TrafArch.platform

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.fail
import org.junit.Test

class PickerResultTest {
    @Test fun confirmedWithoutUriReleasesTheSelectionBeforeReportingFailure() {
        val events = mutableListOf<String>()
        val uri = pickerUriOrFinish<String>(
            confirmed = true,
            uri = null,
            release = { events.add("released") },
            onCancel = { fail("A confirmed selection is not a cancellation") },
            onMissingUri = { events.add("failed") },
        )
        assertNull(uri)
        assertEquals(listOf("released", "failed"), events)
    }

    @Test fun cancellationReleasesTheSelectionAndIgnoresAnyReturnedData() {
        for (data in listOf(null, "unused")) {
            val events = mutableListOf<String>()
            val uri = pickerUriOrFinish(
                confirmed = false,
                uri = data,
                release = { events.add("released") },
                onCancel = { events.add("cancelled") },
                onMissingUri = { fail("Cancellation must not report a transfer failure") },
            )
            assertNull(uri)
            assertEquals(listOf("released", "cancelled"), events)
        }
    }

    @Test fun validSelectionKeepsTheRequestUntilItsTransferFinishes() {
        val selected = Any()
        val uri = pickerUriOrFinish(
            confirmed = true,
            uri = selected,
            release = { fail("The transfer still owns the request") },
            onCancel = { fail() },
            onMissingUri = { fail() },
        )
        assertSame(selected, uri)
    }
}
