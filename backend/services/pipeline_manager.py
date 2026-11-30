from datetime import datetime
import numpy as np
from detectors.face_detector import FaceDetector
from detectors.plate_detector import PlateDetector
from detectors.ocr_reader import OCRReader
from services.parking_service import ParkingService


class PipelineManager:
    def __init__(self):
        self.face_detector = FaceDetector("models/face_best.onnx")
        self.plate_detector = PlateDetector()
        self.ocr_reader = OCRReader("models/ocr_resnet18.onnx", "models/ocr_classes.json")
        self.parking_service = ParkingService("parking.db")

    def read_plate_only(self, plate_img: np.ndarray) -> dict:
        text = self.ocr_reader.read_plate(plate_img)
        return {
            "plate_number": text,
            "status": "OCR_SUCCESS" if text != "-" else "OCR_NOT_DETECTED",
        }

    def _crop_box(self, img: np.ndarray, box: dict) -> np.ndarray:
        h, w, _ = img.shape
        if "bbox" in box:
            x1, y1, x2, y2 = map(int, box["bbox"])
        else:
            x1, y1, x2, y2 = int(box["x1"]), int(box["y1"]), int(box["x2"]), int(box["y2"])
        return img[max(0, y1):min(h, y2), max(0, x1):min(w, x2)]

    def process_frame(self, img: np.ndarray, gate_mode: str) -> dict:
        faces = self.face_detector.predict(img)
        plates = self.plate_detector.predict(img)
        timestamp = datetime.now().strftime("%H:%M:%S")
        all_boxes = faces + plates

        if not faces:
            return {
                "timestamp": timestamp,
                "gate_mode": gate_mode,
                "status": "SCANNING",
                "ui_state": "Deteksi Ulang Wajah",
                "plate_number": "-",
                "similarity_score": None,
                "boxes": all_boxes,
            }

        plate_crop = self._crop_box(img, plates[0])
        detected_plate = self.ocr_reader.read_plate(plate_crop)

        if detected_plate == "-" or len(detected_plate) < 3:
            return {
                "timestamp": timestamp,
                "gate_mode": gate_mode,
                "status": "SCANNING",
                "ui_state": "Posisikan Plat di Kotak Bawah",
                "plate_number": "-",
                "similarity_score": None,
                "boxes": all_boxes,
            }

        dummy_similarity = 0.91

        if gate_mode.upper() == "OUT":
            tx = self.parking_service.verify_exit(
                plate_number=detected_plate,
                similarity_score=dummy_similarity,
            )
        else:
            tx = self.parking_service.register_entry(plate_number=detected_plate)

        return {
            "timestamp": timestamp,
            "gate_mode": gate_mode.upper(),
            "ticket_code": tx.get("ticket_code"),
            "status": tx.get("status"),
            "ui_state": tx.get("ui_state"),
            "plate_number": detected_plate,
            "similarity_score": tx.get("similarity_score"),
            "boxes": all_boxes,
        }