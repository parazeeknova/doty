// SPDX-License-Identifier: GPL-2.0-only
#include <linux/atomic.h>
#include <linux/hid.h>
#include <linux/module.h>
#include <linux/usb.h>
#include <linux/version.h>

#define JACK_REPORT 0xf0
#define JACK_REPORT_PAYLOAD_BYTES 31
#define JACK_STATUS_BYTES 16

enum jack_state {
    JACK_UNKNOWN,
    JACK_SPEAKER,
    JACK_AUX,
};

static ssize_t jack_route_show(struct device *dev,
                               struct device_attribute *attr, char *buf) {
    const atomic_t *state = dev_get_drvdata(dev);
    enum jack_state current_state = atomic_read(state);

    return sysfs_emit(buf, "%s\n",
                      current_state == JACK_AUX       ? "aux"
                      : current_state == JACK_SPEAKER ? "speaker"
                                                      : "unknown");
}
static DEVICE_ATTR_RO(jack_route);

static enum jack_state cmedia_jack_decode(u8 status) {
    /* Insertion first reports 1, then 3 after the codec senses the plug. */
    if (status == 0)
        return JACK_SPEAKER;
    if (status == 1 || status == 3)
        return JACK_AUX;
    return JACK_UNKNOWN;
}

static void cmedia_jack_read_status(struct hid_device *hdev) {
    atomic_t *state = hid_get_drvdata(hdev);
    u8 data[JACK_STATUS_BYTES] = {JACK_REPORT};
    enum jack_state route;
    int ret;

    /* The firmware answers GET_REPORT even without a feature descriptor. */
    ret = hid_hw_raw_request(hdev, JACK_REPORT, data, sizeof(data),
                             HID_FEATURE_REPORT, HID_REQ_GET_REPORT);
    if (ret < 3 || data[0] != JACK_REPORT || data[1] != 1)
        return;

    route = cmedia_jack_decode(data[2]);
    /* Keep any newer input event received while the request was in flight. */
    atomic_cmpxchg(state, JACK_UNKNOWN, route);
}

static int cmedia_jack_event(struct hid_device *hdev, struct hid_report *report,
                             u8 *data, int size) {
    atomic_t *state = hid_get_drvdata(hdev);
    enum jack_state route;

    if (report->type != HID_INPUT_REPORT || report->id != JACK_REPORT ||
        size < 3 || data[1] != 0)
        return 0;

    route = cmedia_jack_decode(data[2]);
    if (route != JACK_UNKNOWN)
        atomic_set(state, route);

    return 0;
}

static bool cmedia_jack_match(struct hid_device *hdev, bool ignore_special) {
    return !ignore_special && hid_is_usb(hdev) &&
           to_usb_interface(hdev->dev.parent)
                   ->cur_altsetting->desc.bInterfaceNumber == 3;
}

static int cmedia_jack_probe(struct hid_device *hdev,
                             const struct hid_device_id *id) {
    atomic_t *state;
    struct hid_report *report;
    int ret;

    state = devm_kzalloc(&hdev->dev, sizeof(*state), GFP_KERNEL);
    if (!state)
        return -ENOMEM;
    hid_set_drvdata(hdev, state);
    hdev->quirks |= HID_QUIRK_INPUT_PER_APP;
    ret = hid_parse(hdev);
    if (ret)
        return ret;

    /* This firmware sends f0 input reports but only declares f0 output. */
    report = hid_register_report(hdev, HID_INPUT_REPORT, JACK_REPORT, 0);
    if (!report)
        return -ENOMEM;
    if (!report->size)
        report->size = JACK_REPORT_PAYLOAD_BYTES * 8;
    ret = hid_hw_start(hdev, HID_CONNECT_DEFAULT);
    if (ret)
        return ret;
    ret = hid_hw_open(hdev);
    if (ret)
        goto stop;
    cmedia_jack_read_status(hdev);
    ret = device_create_file(&hdev->dev, &dev_attr_jack_route);
    if (!ret)
        return 0;

    hid_hw_close(hdev);
stop:
    hid_hw_stop(hdev);
    return ret;
}

static void cmedia_jack_remove(struct hid_device *hdev) {
    device_remove_file(&hdev->dev, &dev_attr_jack_route);
    hid_hw_close(hdev);
    hid_hw_stop(hdev);
}

static int cmedia_jack_reset_resume(struct hid_device *hdev) {
    atomic_t *state = hid_get_drvdata(hdev);

    atomic_set(state, JACK_UNKNOWN);
    cmedia_jack_read_status(hdev);
#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 0, 0)
    if (hdev->claimed & HID_CLAIMED_INPUT)
        hidinput_reset_resume(hdev);
#endif
    return 0;
}

static const struct hid_device_id cmedia_jack_devices[] = {
    {HID_USB_DEVICE(0x0b05, 0x6205)}, {}};
MODULE_DEVICE_TABLE(hid, cmedia_jack_devices);

static struct hid_driver cmedia_jack_driver = {
    .name = "doty-cmedia-jack",
    .id_table = cmedia_jack_devices,
    .match = cmedia_jack_match,
    .probe = cmedia_jack_probe,
    .remove = cmedia_jack_remove,
    .raw_event = cmedia_jack_event,
    .reset_resume = cmedia_jack_reset_resume,
};
module_hid_driver(cmedia_jack_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION(
    "Jack detection for the ASUS C-Media 0b05:6205 HID interface");
