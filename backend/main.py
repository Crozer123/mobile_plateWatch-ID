import cv2
import numpy as np
from fastapi import FastAPI, File, Form, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from services.pipeline_manager import PipelineManager

app = FastAPI(title="PlateWatch AI Backend")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

pipeline = PipelineManager()

@app.get("/")
def root():
    return {"message": "PlateWatch AI Backend is running"}

@app.post("/scan")
async def scan_frame(
    file: UploadFile = File(...),
    gate_mode: str = Form("IN"),
):
    contents = await file.read()
    nparr = np.frombuffer(contents, np.uint8)
    img = cv2.imdecode(nparr, cv2.IMREAD_COLOR)

    if img is None:
        return {"error": "Gambar tidak valid"}

    return pipeline.process_frame(img, gate_mode)


@app.post("/detect/ocr")
async def detect_ocr(file: UploadFile = File(...)):
    contents = await file.read()
    nparr = np.frombuffer(contents, np.uint8)
    img = cv2.imdecode(nparr, cv2.IMREAD_COLOR)

    if img is None:
        return {"error": "Gambar tidak valid"}

    return pipeline.read_plate_only(img)


@app.get("/parking/active")
def list_active():
    return {"data": pipeline.parking_service.get_active_vehicles()}


@app.get("/parking/history")
def list_history():
    return {"data": pipeline.parking_service.get_history_vehicles()}

@app.get("/health")
def health_check():
    return {"status": "ok"}


@app.post("/detect-frame")
async def detect_frame(file: UploadFile = File(...)):
    contents = await file.read()
    nparr = np.frombuffer(contents, np.uint8)
    img = cv2.imdecode(nparr, cv2.IMREAD_COLOR)
    if img is None:
        return {"boxes": [], "plate_number": "-", "status": "INVALID_IMAGE"}

    faces = pipeline.face_detector.predict(img)
    plates = pipeline.plate_detector.predict(img)
    all_boxes = faces + plates

    plate_text = "-"
    if plates:
        plate_crop = pipeline._crop_box(img, plates[0])
        plate_text = pipeline.ocr_reader.read_plate(plate_crop)

    return {
        "boxes": all_boxes,
        "plate_number": plate_text,
        "status": "DETECTED" if all_boxes else "SCANNING",
    }


@app.get("/dashboard")
def get_dashboard():
    active = pipeline.parking_service.get_active_vehicles()
    history = pipeline.parking_service.get_history_vehicles()
    return {
        "active_count": len(active),
        "history_count": len(history),
        "active": active,
        "history": history,
    }


@app.post("/reset-mismatch")
def reset_mismatch():
    return {"status": "ok"}


@app.post("/reset-all")
def reset_all():
    return {"status": "ok"}