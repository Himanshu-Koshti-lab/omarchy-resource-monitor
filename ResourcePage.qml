import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// One resource: its graph, any fill meters, the CPU's cores, and figures.
Item {
  id: page
  required property var source   // BarWidget: strings and formatting
  required property var section  // one entry of source.sections

  readonly property real gap: Style.space(12)
  function scrollPage(by) {
    flick.contentY = Math.max(0, Math.min(flick.contentHeight - flick.height, flick.contentY + by * flick.height * 0.8))
  }

  Flickable {
    id: flick
    anchors.fill: parent
    contentHeight: body.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: contentHeight > height + 1
    onHeightChanged: contentY = Math.max(0, Math.min(contentY, contentHeight - height))
    WheelScroll { flickable: flick }

    Column {
      id: body
      width: flick.width
      spacing: page.gap

      Item {
        id: heading
        width: parent.width
        height: title.implicitHeight
        Label { id: title; anchors.left: parent.left; text: page.section.title; font.pixelSize: Style.font.title; font.bold: true }
        Label {
          anchors { right: parent.right; left: title.right; leftMargin: Style.space(16); baseline: title.baseline }
          horizontalAlignment: Text.AlignRight
          text: page.section.subtitle
          dim: true
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(4)
        Item {
          id: axis
          width: parent.width
          height: metric.implicitHeight
          Label { id: metric; anchors.left: parent.left; text: page.section.metric; dim: true }
          Label { anchors.right: parent.right; text: page.section.format(page.section.maximum); dim: true }
        }
        Graph {
          width: parent.width
          // Whatever the rest leaves over.
          height: Math.max(Style.space(110), Math.floor(page.height - heading.height - axis.height
                  - Style.space(4) - below.implicitHeight - 2 * page.gap))
          detailed: true
          values: page.section.values
          maximum: page.section.maximum
          readout: page.section.format
          age: page.source.ageText
          Label {
            anchors.centerIn: parent
            visible: page.section.hint !== ""
            text: page.section.hint
            dim: true
          }
        }
      }

      Column {
        id: below
        width: parent.width
        spacing: page.gap

        Column {
          width: parent.width
          spacing: Style.space(6)
          visible: page.section.cores.length > 0
          Label { text: page.source.str("perCore"); dim: true }
          Row {
            id: cores
            width: parent.width
            spacing: Style.space(3)
            Repeater {
              model: page.section.cores.length
              Rectangle {
                required property int index
                readonly property real load: Number(page.section.cores[index]) || 0
                width: (cores.width - cores.spacing * (page.section.cores.length - 1)) / page.section.cores.length
                height: Style.space(40)
                color: Util.alpha(Commons.Color.popups.text, 0.08)
                Rectangle {
                  anchors.bottom: parent.bottom
                  width: parent.width
                  height: parent.height * parent.load / 100
                  color: Commons.Color.accent
                  Behavior on height { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
                }
              }
            }
          }
        }

        Repeater {
          model: page.section.meters
          Column {
            required property var modelData
            width: parent.width
            spacing: Style.space(4)
            Item {
              width: parent.width
              height: meterName.implicitHeight
              Label { id: meterName; anchors.left: parent.left; text: modelData.label; dim: true }
              Label { anchors.right: parent.right; text: modelData.text }
            }
            Rectangle {
              width: parent.width
              height: Style.space(6)
              radius: height / 2
              color: Util.alpha(Commons.Color.popups.text, 0.12)
              Rectangle {
                anchors.left: parent.left
                width: parent.width * Math.max(0, Math.min(1, modelData.share))
                height: parent.height
                radius: parent.radius
                color: modelData.share >= 0.9 ? Commons.Color.urgent : Commons.Color.accent
              }
            }
          }
        }

        Grid {
          id: figures
          width: parent.width
          columns: Math.max(2, Math.min(8, Math.floor(width / Style.space(145))))
          rowSpacing: Style.space(10)
          Repeater {
            model: page.section.figures
            Column {
              required property var modelData
              width: figures.width / figures.columns
              Label { width: parent.width; text: modelData.label; dim: true; horizontalAlignment: Text.AlignLeft }
              Label { width: parent.width; text: modelData.text; font.pixelSize: Style.font.subtitle; horizontalAlignment: Text.AlignLeft }
            }
          }
        }
      }
    }
  }
}
